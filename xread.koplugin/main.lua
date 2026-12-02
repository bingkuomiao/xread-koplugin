-- xread.koplugin/main.lua
-- 流程：书架点书 -> 只抓 1 章 -> 立刻打开阅读器 -> 后台静默缓存后续章节
-- 退出书籍（CloseDocument）时自动中断后台缓存。
-- 数据源：xread-fpk /reader3/*（用 xread/client.lua 封装）
local Autotest = require("xread.autotest")
local Perf = require("xread.perf")
local DataStorage  = require("datastorage")
local LuaSettings  = require("luasettings")
local UIManager    = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local ConfirmBox   = require("ui/widget/confirmbox")
local Trapper      = require("ui/trapper")
local Event        = require("ui/event")
local Device       = require("device")
local Screen       = require("device").screen
local util         = require("util")
local XUtil = require("xread.util")
local lfs          = require("libs/libkoreader-lfs")
-- 不再直接 require("socket.http")：所有请求都经 xread/client 与 xread/http_client，
-- 那里给每个请求单独设超时并保证恢复全局值，绝不在插件里改写 http.TIMEOUT。
local logger       = require("logger")
local _            = require("gettext")
local T            = require("ffi/util").template
local ffiutil      = require("ffi/util")
--- 回收 fork 出的子进程（waitpid），避免僵尸进程残留。
-- ffiutil.runInSubProcess 只负责 fork，回收必须由调用方自己做；
-- 不回收会留下两个真实后果：
--   ① 每做一次「整本缓存 / 整本导出」就留一个 defunct 条目，直到 KOReader 退出；
--   ② 用户点「中止」后子进程仍在后台把整本书跑完（界面说已取消，实际没取消，
--      还在持续发请求、写文件，导出甚至会写出完整 EPUB）。
-- kill_first=true（中止/超时）时先对进程组发 SIGKILL；terminate 之后内核不保证
-- 立刻回收，故最多轮询 2 秒（40 × 50ms），仍未退出再补一刀。
-- ✅ Lua 5.1 通用（ffiutil.sleep 内部是 C.Sleep，不依赖协程）
local function reapSubProcess(pid, kill_first)
    if not pid then return end
    if kill_first then pcall(ffiutil.terminateSubProcess, pid) end
    for _ = 1, 40 do
        if ffiutil.isSubProcessDone(pid) then return end
        ffiutil.sleep(0.05)
    end
    pcall(ffiutil.terminateSubProcess, pid)
    ffiutil.isSubProcessDone(pid)
end
--- 非阻塞回收子进程：每 0.5s 用 waitpid(WNOHANG) 看一次，10s 还没结束就 kill。
-- 不能直接用 reapSubProcess：它内部 sleep 轮询（最多 2s），在退出书籍这种路径上
-- 等于又把 UI 冻 2 秒 —— 和要解决的问题同构。
local function reapSubProcessAsync(pid, tries)
    if not (pid and ffiutil and ffiutil.isSubProcessDone) then return end
    tries = (tries or 0) + 1
    local ok, done = pcall(ffiutil.isSubProcessDone, pid)
    if ok and done then return end
    if tries > 20 then
        pcall(ffiutil.terminateSubProcess, pid)
        return
    end
    UIManager:scheduleIn(0.5, function() reapSubProcessAsync(pid, tries) end)
end
local Client = require("xread.client")
local CoverCache = require("xread.cover_cache")
local BookFilter = require("xread.book_filter")
local ChapterCache = require("xread.chapter_cache")
local MetaCache = require("xread.meta_cache")
local GridShelf = require("xread.shelf_grid")
-- miuread 视觉层（第一步：书架 / 第二步：首页 / 第三步：阅读工具栏）；数据层仍走 xread.client
local MiuiShelf = require("xread.miui.full_shelf_view")
local Repaint = require("xread.miui.repaint")
local MiuiUtil = require("xread.miui.util")
local ReaderToolbar = require("xread.miui.reader_toolbar")
local CatalogView = require("xread.catalog_view")
local QuickPanel = require("xread.quick_panel")
local UICommon = require("xread.ui_common")
local BookExport = require("xread.book_export")
-- 长任务进度框：单实例、文字原地刷新（替代 Trapper:info 的空框闪屏）
local ProgressToast = require("xread.progress_toast")
-- 开书/换章的引擎加载进度条：核心固定画在左上角，开书慢时会长时间挂在首页上。
-- 这里按设置改成屏幕中部（默认）或隐藏，见 xread/engine_progress.lua。
local EngineProgress = require("xread.engine_progress")
-- 漫画包（CBZ）的「第几页 ↔ 第几话」映射：CBZ 没有 TOC，靠它才能显示/跳转正确的章
local ComicLayout = require("xread.comic_layout")
-- 操作状态通道：同步图标在后台任务期间显示「更新中/同步中/…」
local ActivityStatus = require("xread.activity_status")
-- 统一提示框：白底 + 2px 黑边 + 居中文字，全部提示都走它
local MessageBox = require("xread.message_box")
--- 插件版本：唯一来源是插件根目录的 _meta.lua
-- 原来这里硬编码 "0.6.10"，升级到 0.6.13 后关于页/更新提示仍显示旧版本，
-- 两个版本号迟早会再次对不上，所以直接读 _meta.lua。
local function readPluginVersion()
    local src = debug.getinfo(1, "S").source or ""
    if src:sub(1, 1) == "@" then src = src:sub(2) end
    local root = src:match("^(.*[/\\])") or ""
    local ok, meta = pcall(dofile, root .. "_meta.lua")
    if ok and type(meta) == "table" and meta.version then
        return tostring(meta.version)
    end
    return "0.0.0"
end
local XRead = WidgetContainer:extend{
    name = "xread",
    is_doc_only = false,
    version = readPluginVersion(),
}
local SETTINGS_FILE = DataStorage:getSettingsDir() .. "/xread.lua"
local BOOK_DIR = DataStorage:getDataDir() .. "/xread_books"
-- 跨实例运行时状态已提取到 xread/shared.lua（单例，两个实例共用同一份）
local SHARED = require("xread.shared")
-- 前向声明：标题比对要按正文拼 HTML 时同一套简繁规则换算（zhText 定义在下面）
local zhText
--- 章节标题归一化：去掉所有空白，便于和原生 TOC 的 h2 文本逐字对齐
local function normTitle(s)
    return (tostring(s or ""):gsub("%s+", ""))
end
--- 0.6.146：crengine 会为 HTML 的 <title> 生成一条「空标题」TOC 条目（page 通常为 1）。
--- 这条假条目会让「TOC 第几条 → 第几章」整体偏一章：
---   · 读「序章」时页尾/工具栏显示成「第 1 章」（真机反馈）；
---   · 读第 421 章（第四百二十章）时工具栏/目录落到第 422 章。
--- 这里统一按「标题非空」过滤；按 toc 表身份缓存，避免每次重绘都重建。
local function xreadTocEntries(ui)
    local tm = ui and ui.toc
    local raw = tm and tm.toc
    if type(raw) ~= "table" or #raw == 0 then return nil, nil end
    local cache = tm._xread_toc_cache
    if cache and cache.src == raw then return cache.list, raw end
    local list = {}
    for i = 1, #raw do
        local e = raw[i]
        local t = e and e.title
        if type(t) == "string" and t:gsub("%s", "") ~= "" then
            list[#list + 1] = e
        end
    end
    tm._xread_toc_cache = { src = raw, list = list }
    return list, raw
end
--- 当前页所属的原生 TOC 标题（就是 h2 的原文）。拿不到返回 nil。
local function tocTitleAtPage(ui, pageno)
    if not (ui and ui.toc) then return nil end
    local p = tonumber(pageno) or 1
    local ok, t = pcall(function() return ui.toc:getTocTitleByPage(p) end)
    if ok and type(t) == "string" and normTitle(t) ~= "" then return normTitle(t) end
    -- 原生命中的是 <title> 那条空标题条目：按过滤后的条目再查一次
    local list = xreadTocEntries(ui)
    if not list then return nil end
    local best
    for i = 1, #list do
        if (tonumber(list[i].page) or 0) <= p then best = list[i] end
    end
    if best and type(best.title) == "string" then
        local bt = normTitle(best.title)
        if bt ~= "" then return bt end
    end
    return nil
end
--- 章标题是否等于 TOC 标题（h2 写入时做过简繁转换，这里也转一次再比）
local function titleEq(raw, want)
    if raw == nil or want == nil then return false end
    if normTitle(raw) == want then return true end
    local ok, conv = pcall(zhText, tostring(raw))
    return ok and normTitle(conv) == want or false
end
--- 按「当前页的 TOC 标题」在 [first, first+count-1] 里反查章节号。
--- 同名章（多个卷/重名节点）取离 guess 最近的那个，避免互相串。
--- 找不到返回 nil（调用方回落到按页码比例）。
local function chapterByTocTitle(ui, pageno, chapters, first, count, guess)
    local want = tocTitleAtPage(ui, pageno)
    if not want or type(chapters) ~= "table" then return nil end
    local last = math.min(#chapters, first + count - 1)
    local best, best_d
    for i = math.max(1, first), last do
        local ch = chapters[i]
        local raw = type(ch) == "table" and (ch.title or ch.name) or nil
        if titleEq(raw, want) then
            local d = guess and math.abs(i - guess) or 0
            if not best or d < best_d then best, best_d = i, d end
        end
    end
    return best
end
--- 当前页 → 当前章节序号（1 基）。
-- TOC 是「每章一个起始页」的升序数组（原生 h2 或正文扫描注入），
-- 用二分找最后一个 page <= pageno 的条目；条目数与章节数对不上时按比例映射。
-- 0.6.137：比例映射只在极端情况兜底。换章瞬间原生 TOC 可能还是「上一份文档」的、
-- 或条目数恰好和本章数相同，按页码算就会落到隔壁章（真机：实际 264 章，
-- 工具栏/目录显示 263）。h2 就是章节标题，所以先用「当前页的 TOC 标题」反查同名章，
-- 命中即为精确值，与 TOC 新不新鲜、条目数对不对都无关。
-- @return number|nil
local function pageChapterIndex(ui, pageno, chapters, doc_first, doc_last)
    -- 0.6.138：漫画（CBZ）没有 TOC，页码→章节只能靠包内布局换算。
    -- 放在最前面，避免落到下面「无 TOC 且无文档范围 → return nil」的兜底：
    -- 一旦返回 nil，SHARED.index 不再更新，工具栏章节名/目录「在读」/页尾
    -- 章节名就会一直停在打开那一刻的那一话。
    local cl = SHARED.comic_layout
    if type(cl) == "table" and #cl > 0 then
        local hit = ComicLayout.at(cl, pageno)
        if hit and hit.chapter then
            local total_c = type(chapters) == "table" and #chapters or 0
            if total_c > 0 then
                return math.max(1, math.min(total_c, hit.chapter))
            end
            return hit.chapter
        end
    end
    local toc = xreadTocEntries(ui)
    local has_toc = type(toc) == "table" and #toc > 0
    local total = type(chapters) == "table" and #chapters or 0
    local first = tonumber(doc_first) or 1
    local doc_count = (tonumber(doc_last) or 0) - first + 1
    pageno = tonumber(pageno) or 1
    local toc_idx = 0
    if has_toc then
        local lo, hi = 1, #toc
        while lo <= hi do
            local mid = math.floor((lo + hi) / 2)
            if (tonumber(toc[mid].page) or 0) <= pageno then
                toc_idx = mid
                lo = mid + 1
            else
                hi = mid - 1
            end
        end
        if toc_idx == 0 then toc_idx = 1 end
    end
    -- 当前文件只拼了「起始章 .. 起始章+N」这一段，TOC 也只覆盖这一段：
    -- 文档内第 idx 章 = 全书第 doc_first + idx - 1 章。
    local idx
    if doc_count > 0 then
        -- 文档实际跨了几章：原生 TOC 是「已经解析完的这份文档」的目录，最可信。
        -- doc_last 是我们自己记账（写入时 contig_end），后台补章把新章追加进文件后、
        -- 文档已经能翻到新章了，doc_last 却要等 hotReload 才更新 —— 这期间
        -- doc_count 偏小，按它推算就会停在老章上（真机：实际 264，工具栏/目录 263）。
        local span = doc_count
        if has_toc and #toc > span then span = #toc end
        local guess
        if has_toc then
            -- TOC 条目 = 文档里的 h2 = 一章一个，直接按条目序号换算
            guess = first + toc_idx - 1
        else
            -- 完全没有 TOC：只能按当前页在本文件里的相对位置换算
            local pages = 1
            pcall(function()
                local footer = ui and ui.view and ui.view.footer
                pages = tonumber(footer and footer.pages) or 1
            end)
            local pos = math.max(0, math.min(1, (pageno - 1) / math.max(1, pages)))
            guess = first + math.floor(pos * span)
        end
        -- 0.6.137：h2 就是章节标题，所以用「当前页的 TOC 标题」在文档章范围内
        -- 反查同名章。命中即为精确值（同名章取离 guess 最近的），
        -- 与 TOC 的页码新不新鲜、条目数对不对都无关 —— 这一步兜住了上面两种推算。
        local by_title = chapterByTocTitle(ui, pageno, chapters, first, span, guess)
        idx = by_title or guess
    elseif has_toc then
        idx = toc_idx
        -- 没有文档范围信息（非 xread 文档）：条目数与章节数不符时按比例映射
        if total > 0 and #toc ~= total then
            idx = math.max(1, math.min(total, math.floor(idx / #toc * total + .5)))
        end
    else
        return nil
    end
    if total > 0 then idx = math.max(1, math.min(total, idx)) end
    return idx
end
--- 算出来的章节是否和「当前页的原生 TOC 标题」一致。
-- 换章/跳章瞬间原生 TOC 还没重建时会不一致，调用方据此稍后重算一次。
-- 返回 true / false，拿不到任何一方信息时返回 nil（无从判断，别触发重算）。
local function chapterTitleAgrees(ui, pageno, chapters, idx)
    local want = tocTitleAtPage(ui, pageno)
    if not want then return nil end
    local ch = type(chapters) == "table" and chapters[tonumber(idx) or 0] or nil
    local raw = type(ch) == "table" and (ch.title or ch.name) or nil
    if raw == nil or tostring(raw) == "" then return nil end
    return titleEq(raw, want)
end
local BG = { job = nil }
-- 简繁转换模式：拼正文（textToHtmlParas / chapterBlock）时按它转字。
-- 放在模块级是因为拼正文的函数是文件内 local，拿不到 self。
-- 模块**懒加载**：zh_convert.lua 有 47KB 字表，只有真的切到「简体/繁体」时才 require，
-- 绝大多数用户全程用不到，不需要在开机时把它读进来占内存。
local ZhConvert

zhText = function(s)
    local mode = SHARED.zh_mode
    if mode == "s" or mode == "t" then
        if not ZhConvert then
            local ok_req, mod = pcall(require, "xread/zh_convert")
            ZhConvert = ok_req and mod or nil
        end
        if ZhConvert then
            local ok, out = pcall(ZhConvert.convert, tostring(s or ""), mode)
            if ok and out then return out end
        end
    end
    return s
end
-- 前向声明：开书流程先于「后台静默缓存」段使用它
local startBg
-- ---------- 小工具 ----------

local function htmlEscape(s)
    s = tostring(s or "")
    s = s:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")
    return s
end
-- HTML 正文头部：h2 新章强制换页、标题加大加粗；段落两字符缩进、无多余空白
local function chapterHtmlHead(title)
    return '<!DOCTYPE html><html><head><meta charset="utf-8"><title>'
        .. htmlEscape(title)
        .. '</title><style>'
        .. 'body { margin: 0; }'
        .. 'h1 { font-weight: bold; font-size: 1.8em; text-align: center; margin: 0.3em 0 0.8em 0; }'
        .. 'h2 { page-break-before: always; font-weight: bold; font-size: 1.5em; margin-top: 0.2em; margin-bottom: 0.6em; }'
        .. 'p { text-indent: 2em; margin: 0; }'
        .. '</style></head><body>'
end
-- 正文纯文本 -> <p> 段落：折叠所有空白行，杜绝大片空白
local function textToHtmlParas(text)
    local out = {}
    for line in tostring(text or ""):gmatch("[^\n]+") do
        line = line:gsub("^%s+", ""):gsub("%s+$", "")
        if line ~= "" then out[#out + 1] = "<p>" .. htmlEscape(zhText(line)) .. "</p>" end
    end
    return table.concat(out, "\n")
end
-- 章节块（HTML）：新章从新页开始，h2 标题加大加粗；不含 head（开书时统一写一次），
-- 也不写 </body>，方便后台缓存追加
local function chapterBlock(title, text)
    return '<h2>' .. htmlEscape(zhText(tostring(title or ""))) .. '</h2>\n'
        .. textToHtmlParas(text) .. '\n'
end

local safeFileName = XUtil.safeFileName
--- 本地整本缓存的文件名主干：bookUrl 的 64 位指纹
-- 0.6.151（D19）：原来拼「书名 + 32 位 DJB2」——
--   ① 32 位只有 4G 空间，书源多/书名长时有撞库风险（撞了就是读别人的正文）；
--   ② 书名一变（后端改名）主干就变，旧 .html/.cbz/.comic 全成孤儿，白占额度。
-- 现在只吃 bookUrl（无 bookUrl 才退回 origin/书名），16 位十六进制，
-- 改名不换文件。旧命名由 migrateLegacyBookFiles / removeBookCacheFiles 兜底清理。
local function bookCacheStem(book)
    local url = tostring(book.bookUrl or book.origin or book.name or "")
    return XUtil.hash64(url)
end

--- 0.6.151（D19）：把旧命名（<书名>_<8位hash>_N.ext 等）迁移到新主干。
-- 只有「新文件不存在 + 旧文件存在」才 rename，纯本地操作、无网络、按书跑一次。
-- 兼容三种旧写法：
--   <safe(name)>_<hash32>_<N>.cbz / .html          （0.6.139~0.6.150）
--   <safe(name)>_<N>.cbz / .html                    （0.6.138 及更早，无指纹）
local function migrateLegacyBookFiles(book)
    if type(book) ~= "table" then return end
    local new_stem = bookCacheStem(book)
    local name = tostring(book.name or "")
    if name == "" then return end
    local safe = safeFileName(name)
    local url = tostring(book.bookUrl or book.origin or name)
    local legacy_stems = { safe .. "_" .. XUtil.hash(url) .. "_", safe .. "_" }
    local ok, iter, obj = pcall(lfs.dir, BOOK_DIR)
    if not ok then return end
    for fname in iter, obj do
        fname = tostring(fname)
        if fname:match("%.cbz$") or fname:match("%.html$") or fname:match("%.comic$") then
            for _, pre in ipairs(legacy_stems) do
                if #fname > #pre and fname:sub(1, #pre) == pre then
                    local rest = fname:sub(#pre + 1)          -- <N>.cbz / <N>.html / _.comic
                    -- 标记文件固定叫 <stem>_.comic，rest 本身已带前导下划线；包是 <stem>_<N>.*
                    local target
                    if fname:match("%.comic$") then
                        target = BOOK_DIR .. "/" .. new_stem .. "_.comic"
                    else
                        target = BOOK_DIR .. "/" .. new_stem .. "_" .. rest
                    end
                    if lfs.attributes(target, "mode") == nil then
                        pcall(os.rename, BOOK_DIR .. "/" .. fname, target)
                    end
                    break
                end
            end
        end
    end
end
--- 删除某本书在 BOOK_DIR 下的整本缓存文件（.html / .cbz）
-- 删书时原来只清了章节分片和目录缓存，整本缓存的 html/cbz 会一直留在磁盘上。
-- 同时兼容旧命名（只有书名），避免历史文件变成永久孤儿。
local function removeBookCacheFiles(book)
    local prefixes = {
        bookCacheStem(book) .. "_",
        safeFileName(book.name) .. "_",
    }
    local ok, iter, obj = pcall(lfs.dir, BOOK_DIR)
    if not ok then return 0 end
    local targets = {}
    for name in iter, obj do
        -- 0.6.139：漫画标记文件（<stem>_.comic）跟着整本缓存一起清，
        -- 否则删书/清缓存后这本书还带着「我是漫画」的旧结论。
        -- 0.6.143：.cbz.part / .part.txt / .done 是漫画包边车文件，删书必须一起清
        if name:match("%.html$") or name:match("%.cbz$") or name:match("%.comic$")
            or name:match("%.part$") or name:match("%.part%.txt$") or name:match("%.done$")
            or name:match("%.man$") then
            for _, p in ipairs(prefixes) do
                if name:sub(1, #p) == p then
                    targets[#targets + 1] = BOOK_DIR .. "/" .. name
                    break
                end
            end
        end
    end
    for _, f in ipairs(targets) do pcall(os.remove, f) end
    return #targets
end

-- ---------- 漫画判定（0.6.139） ----------
-- 一本书「是不是漫画」原来只靠两条一次性判断：本次进程里有没有开过漫画
-- （SHARED.is_comic），或者本次请求的 HTML 里数到 >= 2 张图。
-- 于是预取线程先把章节转成 "[图 N]" 文本写进缓存之后，判定就再也没机会跑 ——
-- 漫画被当小说渲染成一屏 [图 N]，而且清缓存前永远不恢复（真机「有时有图有时没图」）。
-- 现在把结论落盘成一个标记文件，跨重启有效；判定也提到「读缓存」之前。
local function comicMarkPath(book)
    return BOOK_DIR .. "/" .. bookCacheStem(book) .. "_.comic"
end

--- 0.6.148（D2）：判定收紧用的「去标签正文长度」。
-- 老口径只数图片 URL（>= 2 张就算漫画），小说夹一张封面 + 一张插图就会被
-- 永久钉成漫画；而当年的补救写法「去标签后 < 200 字」又把 <script>/<style>
-- 的内容算进正文（漫画页 JS 动辄几千字），两头都错。
-- 这里先把 script/style/注释整段挖掉再数，只数真正可见的文字。
local function visibleTextLen(html)
    local s = tostring(html or ""):lower()
    s = s:gsub("<script.-</%s*script", " ")
    s = s:gsub("<style.-</%s*style", " ")
    s = s:gsub("<!%-%-.-%-%->", " ")
    s = s:gsub("<[^>]*>", " ")
    s = s:gsub("&nbsp;", " "):gsub("&#%d+;", " "):gsub("&%a+;", " ")
    s = s:gsub("%s+", "")
    return #s
end

--- 图片是否占主体：图片 >= 2 张且可见文字很少，才判漫画
-- 阈值 150 字：网文一章正文几千字，漫画页通常只有标题/上一话这类导航文字。
local COMIC_TEXT_MAX = 150
local function looksLikeComic(html, urls)
    if type(urls) ~= "table" or #urls < 2 then return false end
    return visibleTextLen(html) < COMIC_TEXT_MAX
end

--- 记录「这本书是漫画」（子进程里也可以直接调，父子共享文件系统）
-- 0.6.148：标记里写入书籍指纹。同名不同书 / 改名后的旧标记不会再串到新书上。
local function writeComicMark(book, hint)
    pcall(function()
        util.makePath(BOOK_DIR)
        local f = io.open(comicMarkPath(book), "w")
        if f then
            f:write(string.format("book=%s\nsrc=%s\nt=%d\n",
                tostring(XUtil.hash(tostring(book.bookUrl or book.name or ""))),
                tostring(hint or "unknown"), os.time()))
            f:close()
        end
    end)
end

local function readWhole(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

--- 这本书是否已知是漫画：运行期标记优先，其次看落盘标记。
-- 0.6.148：落盘标记带书籍指纹，对不上就当没有（避免同名书串味）。
local function isComicBook(book)
    if type(book) ~= "table" then return false end
    if SHARED.is_comic and SHARED.book then
        local a = tostring(SHARED.book.bookUrl or SHARED.book.name)
        local b = tostring(book.bookUrl or book.name)
        if a == b then return true end
    end
    local path = comicMarkPath(book)
    if lfs.attributes(path, "mode") ~= "file" then return false end
    local content = readWhole(path) or ""
    local mark = content:match("book=([%w]+)")
    if mark and mark ~= tostring(XUtil.hash(tostring(book.bookUrl or book.name or ""))) then
        return false        -- 旧书/同名书留下的标记，不算
    end
    return true
end

local function fileSize(path)
    if not path then return 0 end
    local ok, size = pcall(function() return lfs.attributes(path, "size") end)
    if ok and tonumber(size) then return tonumber(size) end
    return 0
end
-- 网络小说读到底不该弹“文档结束”对话框，交给插件自动续章。
-- 改的是 KOReader 全局设置，所以把原值同时记在插件自己的配置里，
-- 万一是进程被杀掉没恢复，下次启动 FileManager 时还能补回来。
local function disableEndPopup()
    if not G_reader_settings then return end
    if SHARED.prev_end_action == nil then
        SHARED.prev_end_action = G_reader_settings:readSetting("end_document_action") or "pop-up"
        if SHARED.prev_end_action ~= "nothing" then
            G_reader_settings:saveSetting("end_document_action", "nothing")
            G_reader_settings:flush()
            if SHARED.settings then
                SHARED.settings:saveSetting("_prev_end_action", SHARED.prev_end_action)
                SHARED.settings:flush()
            end
        end
    end
end
local function restoreEndPopup()
    if G_reader_settings and SHARED.prev_end_action then
        G_reader_settings:saveSetting("end_document_action", SHARED.prev_end_action)
        G_reader_settings:flush()
    end
    SHARED.prev_end_action = nil
    if SHARED.settings then
        SHARED.settings:delSetting("_prev_end_action")
        SHARED.settings:flush()
    end
end
-- 丢掉已经排队的重绘请求。热加载/换文档会「先关旧文档、再开新文档」，
-- 中间若有重绘，就会把底下的书架/首页画出来（真机表现为正文翻到本批末尾闪一下书架）。
-- 清掉脏区让墨水屏保持上一页，等新文档 show 时自己重绘。
local function drop_pending_repaint()
    pcall(function()
        UIManager._dirty = {}
        UIManager._refresh_func_stack = {}
    end)
end
-- 热加载同一个文件（追加了新章节后用），要避免把它当成“退出书籍”而中断后台缓存
local function hotReload(ui, path)
    if not ui or not ui.document or ui.document.file ~= path then return end
    SHARED.reloading = true
    -- 加载期间屏蔽触摸，避免连点把这一下算到新文档上
    if Device.input and Device.input.inhibitInputUntil then
        Device.input:inhibitInputUntil(1.0)
    end
    local ok, err = pcall(function()
        -- after_close_callback 在旧文档关掉、新文档加载前执行：在这里清重绘
        ui:reloadDocument(function() drop_pending_repaint() end, true)
    end)
    SHARED.reloading = false
    if not ok then
        logger.warn("xread hot reload failed:", tostring(err))
        -- 失败兜底：保证最终能刷回来，不要停在旧画面
        UIManager:scheduleIn(0.2, function()
            if UIManager._exit_code == nil then UIManager:setDirty("all", "full") end
        end)
    end
end
-- ---------- UI 辅助 ----------
-- 统一提示：所有 InfoMessage 都从这里出，保证样式（白底黑边黑字居中）一致。
--
-- v0.6.33 起不再自动消失：原来按内容长度给 4~8s 的 timeout，长一点的错误原因
-- 常没读完就没了，用户只能反复触发同一个错误去「抢读」。
-- 现在固定「知道了」按钮 + 右上角 ✕ 两个出口，且点卡片外区域不关闭
-- （dismissable=false），必须由用户明确关掉。
--- 提示卡（统一走 dialog_card.Card）。
---
--- 分层由调用点显式给出，本函数不再对文案做「找冒号 / 匹配失败$ / 抠末尾括号」
--- 的隐式猜测——那种做法文案一改标点就错位，且会对本不需要分层的普通提示误伤。
--- 两种用法：
---   showInfo("纯文本")                            —— 整句作为 msg，不解析
---   showInfo{ title="失败：", msg="连接超时", note="（服务器无响应）" }
--- 提示卡一律等用户手动关闭，不设 timeout（v0.6.33 起，见 TC-35）：历史调用里
--- 的第二参数 timeout 早已废弃、传了也不生效，相关传参已一并清除。
--- 自动演验收只认 notice_shown/closed 的 id，len 保留为拼接全文长度以兼容旧日志。
function XRead:showInfo(text_or_opts)
    local title, msg, note
    if type(text_or_opts) == "table" then
        local o = text_or_opts
        title = o.title
        msg = o.msg or o.text
        note = o.note
    else
        msg = tostring(text_or_opts or "")
    end
    if (not msg or msg == "") and not (title and title ~= "") then return end
    -- 0.6.100：所有提示性弹窗（showInfo，单「知道了」按钮）标题统一为「操作提示」。
    -- 调用点过去会把语义塞进 title（登录失败 / 下载失败 / 账号已保存但重登失败…），
    -- 标题统一后这些语义并入正文，避免「一律操作提示」把有用信息吞掉。
    -- 注意：带操作按钮的确认框（confirm / showBackendIssue）不经过本门面，
    -- 它们的语义标题（下载书籍 / 缓存书籍 / 删除书籍 / 检查更新…）照旧保留。
    if title and title ~= "" then
        title = tostring(title)
        if title ~= _("操作提示") then
            msg = tostring(msg or "")
            if msg == "" then
                msg = title
            elseif not msg:find(title, 1, true) then
                msg = title .. "\n" .. msg
            end
        end
    end
    title = _("操作提示")
    -- 每个提示一个序号：自动演验收据此断言「同一张卡没有被自动关掉」
    self._notice_seq = (self._notice_seq or 0) + 1
    local id = self._notice_seq
    if Autotest.enabled() then
        local full = (title or "") .. (msg or "") .. (note or "")
        -- 验收要核对文案本身（0.6.139 起账号失败提示精简为一句）
        self._last_notice_text = tostring(msg or "") .. " || " .. tostring(note or "")
        Autotest.log("notice_shown id=" .. tostring(id) .. " len=" .. tostring(#full))
    end
    MessageBox.show{
        title = title,
        msg = msg,
        note = note,
        -- 0.6.98：普通提示卡点「弹窗外」=关闭；点弹窗内非按钮区无反应。
        dismissable = true,
        buttons = { { text = _("知道了"), bold = true } },
        on_close = function()
            if Autotest.enabled() then
                Autotest.log("notice_closed id=" .. tostring(id))
            end
        end,
    }
end
--- 统一轻量提示门面：操作完成的「结果反馈」（已刷新/已同步/已取消/下载完成…）
--- 走这里，自动消失、不打断阅读；与 showInfo（必须手动关的模态卡）分工明确。
--- 所有 feature 模块都调 self:toast()，不再各自 new 原生 InfoMessage。
function XRead:toast(text, timeout)
    return MessageBox.toast(text, timeout)
end

-- 后台同步网络任务是否该让路：首页/书架之上盖了弹层（更多/设置/账号等）时，
-- 同步 HTTP 会卡住 UI 线程，导致弹层里的点击要等十几秒才有反应。
-- 判定方式：栈顶可见 widget 不是首页/书架视图本身，就认为有弹层，后台任务改期。
function XRead:_uiHasOverlay()
    local top = UIManager:getTopmostVisibleWidget()
    if not top then return false end
    if top == self._home_view or top == self._shelf_view then return false end
    return true
end
-- 同步网络后台任务：弹层打开期间改期再跑（每 1.5s 重试，最多等 60s 就放弃）。
-- 这些请求阻塞 UI 线程，若在弹层里触发，点选项会卡到请求结束才响应。
--- 把「结果只影响缓存」的同步网络请求丢到子进程跑，UI 线程零阻塞。
-- 0.6.137：退出书籍 → 回首页这条路上原本有两处同步 HTTP（退出上传进度、
-- 回首页 1s 后的书架静默刷新），后端一慢就把 UI 冻住好几秒；用户看到的是
-- 「点阅读X/插件管理没反应，过很久才恢复」。这两处的结果本来只写缓存，
-- 晚几秒完全无所谓，没有理由占着主线程。
-- 返回 true 表示已经交给子进程；false 表示环境没有 ffiutil（极老版本），
-- 调用方自己决定要不要退化成同步请求。
function XRead:_spawnNetTask(fn)
    if not (ffiutil and type(ffiutil.runInSubProcess) == "function") then return false end
    local ok, pid = pcall(ffiutil.runInSubProcess, fn, false)
    if ok and type(pid) == "number" then
        reapSubProcessAsync(pid)
        return true
    end
    return false
end

function XRead:_scheduleNetJob(delay, job, max_wait)
    local waited = 0
    local function attempt()
        -- 后端刚被判定不可达：直接放弃这轮后台请求。
        -- 否则首页心跳/封面重试会每 30s 把 UI 冻结一次，用户只会觉得「整机卡死」。
        if not self:_backendUsable() then return end
        if self:_uiHasOverlay() and waited < (max_wait or 60) then
            waited = waited + 1.5
            UIManager:scheduleIn(1.5, attempt)
            return
        end
        job()
    end
    UIManager:scheduleIn(delay or 0, attempt)
end
-- 统一的后台执行入口：一律静默，只有失败才弹一次错误提示。
-- 不弹「加载中/正在…」模态框——弹窗会吞掉用户点击并触发 Trapper 的
-- Paused 确认框；静默模式下任务期间的点击只是排队，任务结束后立即生效。
-- 验收用高精度时间戳（socket 可用时到毫秒，否则退到秒）
-- 高精度时间源（唯一实现）：socket.gettime 秒数；socket 不可用时退到 os.time()。
-- autotest_now（验收费时，格式化字符串）与 now_ms（连接耗时/进度节流）共用它。
local function highres_time()
    local ok, socket = pcall(require, "socket")
    if ok and socket and socket.gettime then
        return socket.gettime(), true
    end
    return os.time(), false
end
-- 验收费时用：socket 可用时格式化到毫秒，否则退到秒级整数（与收敛前逐字一致）
local function autotest_now()
    local t, precise = highres_time()
    return precise and string.format("%.3f", t) or tostring(t)
end
-- 毫秒时间戳：测连接耗时、更新进度节流都用它（socket 不可用时退到秒级）
local function now_ms()
    return highres_time() * 1000
end
-- 把底层异常洗成人话：去掉 client.lua:141: 这类源码位置、URL，
-- 常见网络错误映射成中文；其余保留原文并截断
local function readable_error(msg)
    local s = tostring(msg or "")
    s = s:gsub("[%w_%-%./]+%.lua:%d+:%s*", "")
    s = s:gsub("https?://%S+", _("（服务器地址）"))
    -- 本机绝对路径（下载/导出写出的文件，如 /mnt/us/documents/xread/xxx.epub）
    -- 对用户没有意义又太长：统一折叠成「（本机文件）」，避免错误弹窗里露出一串路径。
    -- 至少两段以上才匹配，避免误伤文案里的单个斜杠。
    s = s:gsub("/[%w%.%-%_]+(:/?[%w%.%-%_]+)+/?", _("（本机文件）"))
    s = s:gsub("%s+", " ")
    local low = s:lower()
    if low:find("endpoint is not connected", 1, true)
            or low:find("connection refused", 1, true)
            or low:find("connect failed", 1, true) then
        return _("无法连接服务器（地址或端口不通）")
    elseif low:find("timed out", 1, true) or low:find("timeout", 1, true) then
        return _("连接超时（服务器无响应）")
    elseif low:find("name or service not known", 1, true)
            or low:find("host not found", 1, true) then
        return _("服务器地址无法解析")
    elseif low:find("network is unreachable", 1, true) then
        return _("网络不可达（检查 Wi-Fi）")
    end
    if #s > 90 then s = s:sub(1, 90) .. "…" end
    return s
end

--- 把一条可读错误拆成「主信息 + 行内说明」两层，供失败类提示卡显式传分层。
--- 只抠末尾全角「（…）」作 note，其余原样作 msg；这是唯一允许拆括号的地方，
--- 且由调用点显式调用（showInfo 本身不再做任何隐式解析）。
--- @return msg, note（note 可能 nil）
local function readable_error_parts(msg)
    local s = readable_error(msg)
    local ob = s:find("（", 1, true)
    if ob and s:match("）$") then
        local cb = s:find("）", ob, true)
        if cb and cb > ob then
            return s:sub(1, ob - 1), s:sub(ob, cb + 2)
        end
    end
    return s, nil
end

--- 去掉错误文案里的通用前缀，只留原因（0.6.139）
-- 「登录失败: 密码错误」「后端返回 400：密码错误」→「密码错误」。
-- 提示卡正文已经写了「登录失败」，note 再重复一遍就是冗余。
-- 注意：全角冒号是多字节，不能用 [:：] 这种字节类去匹配（会切坏 UTF-8）。
local FW_COLON = string.char(0xEF, 0xBC, 0x9A)   -- U+FF1A ：
local function strip_error_prefix(msg)
    local s = tostring(msg or ""):gsub("^%s+", ""):gsub("%s+$", "")
    for _ = 1, 2 do
        s = s:gsub("^登录失败%s*", "")
        s = s:gsub("^后端返回%s*%d+%s*", "")
        if s:sub(1, #FW_COLON) == FW_COLON then
            s = s:sub(#FW_COLON + 1)
        elseif s:sub(1, 1) == ":" then
            s = s:sub(2)
        end
        s = s:gsub("^%s+", "")
    end
    return s
end

-- ---------- 后端可用性守卫 ----------
-- 背景：地址填错 / 后端没起时，插件里所有 HTTP 都是 UI 线程上的同步调用。
-- 以前点「我的首页 / 我的书架 / 测试连接 / 更新」会整机冻结十几秒到半分钟，
-- 画面停在原处、点击毫无反应，也**不报任何错**——用户只能以为插件坏了。
--
-- 现在：真要发网络请求之前，先用子进程做一次 2.5s 的 TCP 探活（UI 不冻结），
-- 失败立刻弹一条「连不上哪台机器 + 去地址管理改」的提示，并在 25s 内不再重试，
-- 避免用户每点一次都白等一次超时。探活通过后才在主线程发正式请求。
local BackendProbe = require("xread.backend_probe")
-- 后端不可达后的冷却窗口（秒）
local BACKEND_DOWN_COOLDOWN = 25
--- 当前配置的后端地址（空串表示还没填）
function XRead:backendAddress()
    return tostring(self:getSetting("address", "") or "")
end
--- 把 http://1.2.3.4:7777/ 缩成 1.2.3.4:7777，提示里更短更好认
local function display_address(addr)
    local s = tostring(addr or ""):gsub("^%s+", ""):gsub("%s+$", "")
    s = s:gsub("^%a[%w+.-]*://", ""):gsub("/+$", "")
    return s ~= "" and s or _("未设置")
end
--- 冷却期内返回上次失败原因，否则 nil
function XRead:_backendDownReason()
    local down = self._backend_down
    if type(down) ~= "table" then return nil end
    if os.time() - (tonumber(down.at) or 0) >= BACKEND_DOWN_COOLDOWN then
        self._backend_down = nil
        return nil
    end
    return tostring(down.reason or "")
end
--- 地址改动 / 手动重试后解除冷却
function XRead:clearBackendDown()
    self._backend_down = nil
end
--- 记录一次后端不可达（后台任务用：静默记录，不弹窗）
function XRead:markBackendDown(reason)
    self._backend_down = { at = os.time(), reason = tostring(reason or "") }
end
--- 后端类问题的统一弹窗：居中等宽卡片，一句话说明现状，
--- 底部「修改」直达地址管理，右边「忽略」继续用缓存；右上角另有 ✕。
--- 文案按 Dialog Kit 三槽位分层：msg 主信息浓墨加粗、note 说明弱化。
--- 兼容老的 title+text 调用：text 按换行拆段，单行整段作主信息。
function XRead:showBackendIssue(opts)
    opts = opts or {}
    local msg, note = opts.msg, opts.note
    if not msg then
        local text = tostring(opts.text or "")
        local first, rest = text:match("^([^\n]*)\n(.*)$")
        msg = first or text
        if not note and rest and rest ~= "" then note = rest end
    end
    -- note 兜底洗白：有调用点直接把底层异常 tostring 塞进 note，
    -- 会把 client.lua:317: HTTP GET 失败: 400 这类源码位置/路径露给用户。
    if note then note = readable_error(note) end
    MessageBox.confirm{
        title = opts.title or _("连不上服务器"),
        msg = msg,
        note = note,
        sticky = true,
        ok_text = _("修改"),
        callback = function(ok)
            if ok then self:showServerManage() end
        end,
    }
end
--- 统一的后端不可达提示：说清楚「连的是哪台、为什么」，并给可操作的按钮
function XRead:notifyBackendDown(reason, silent)
    self:markBackendDown(reason)
    local msg = T(_("连不上 %1"), display_address(self:backendAddress()))
    local note = T(_("%1，点「修改」改地址。"), readable_error(reason))
    logger.warn("xread backend unreachable:", self:backendAddress(), tostring(reason))
    if Autotest.enabled() then
        Autotest.log("backend_down " .. tostring(reason))
    end
    if not silent then
        self:showBackendIssue{ title = _("无法连接后端"), msg = msg, note = note }
    end
end
--- 探活期间的等待提示。
-- v0.6.33：不再用系统 Notification 小横幅（一闪而过、字小、还抢不到焦点），
-- 改成同一套居中卡片；探活有结论后由 withBackend 主动收起（成功即进入内容，
-- 失败由失败卡接替），所以它不算「会自己消失的通知」——它是过程态。
-- 文案按 Dialog Kit 分层：横线上方是主信息（服务器 IP:port），下方横线分隔出
-- 状态行「连接中」——即「正在跟谁连 / 现在什么状态」一眼分清。
function XRead:showConnectingToast(addr)
    if Autotest.enabled() then
        Autotest.log("connecting_toast addr=" .. display_address(addr))
    end
    self._connecting_box = MessageBox.show{
        msg = display_address(addr),
        status_line = _("连接中"),
        dismissable = false,
    }
end

--- 收起探活等待卡（探活结束、无论成败都调）
function XRead:_hideConnectingToast()
    local box = self._connecting_box
    self._connecting_box = nil
    if not box then return end
    pcall(function() box:close() end)
    -- 连接卡是探活过程卡：收起后紧接着业务 UI（同步进度卡 / 失败卡 / 内容页）
    -- 就会画上来。Box:close 默认走 120ms 延迟合并的局部刷新，残影还没清掉，
    -- 新卡已经叠上去（真机表现为「正在同步」和「正在连接」两张卡上下叠着）。
    -- 这里立即整屏刷新一次，保证过程卡先彻底消失。
    pcall(function() Repaint.commit() end)
end
--- 首页秒开后的「软失败」提示：与 notifyBackendDown 的模态卡片同一套样式，
--- 一句话说现状 + 给出路，本次启动只提示一次（手动关闭后才算看完）。
-- 只对「本地有缓存、之前连通过」的首页生效：无缓存时 withBackend 已经弹过模态引导。
function XRead:notifyBackendSoftDownOnce()
    if self._home_soft_down_notified then return end
    -- 不依赖 openHome 是否走过（从书里返回首页走 showHome），直接看本地缓存：
    -- 有缓存 = 之前连通过，这次连不上才提示；无缓存时 withBackend 会弹窗。
    local cached = self.meta_cache:getShelf(nil)
    if not cached or #cached == 0 then return end
    self._home_soft_down_notified = true
    -- 与「移除书籍」确认框同一张居中卡片：一句话说现状 + 给出路，
    -- 点「修改」直达地址管理，点「忽略」或 ✕ 则继续看缓存书架。
    self:showBackendIssue{
        title = _("后端连不上"),
        text = _("当前显示的是缓存书架，仍可正常阅读。"),
    }
    if Autotest.enabled() then Autotest.log("soft_backend_down") end
end
--- 网络入口统一守卫：先探活，再执行 fn。
-- @param fn     function() 探活通过后在主线程执行
-- @param opts   { force=忽略冷却, timeout=探活秒数, connecting=显示「正在连接…」 }
-- v0.6.44：默认**不再**弹「正在连接」过程卡。用户明确要求这个过程提示只在
-- 「测试连接」里出现；日常点更新/进书时一闪一闪的模态卡片既挡内容又没信息量。
-- 连不上时仍然照旧弹失败卡片（那才是需要用户处理的信息）。
-- @return boolean 是否已受理（false = 直接失败并已提示）
function XRead:withBackend(fn, opts)
    opts = opts or {}
    local addr = self:backendAddress()
    if addr == "" or addr:match("^%s*$") then
        if not opts.quiet then
            self:showBackendIssue{
                title = _("还没有设置后端地址"),
                text = _("现在显示的是本地缓存，点「修改」填写 IP 和端口。"),
            }
        end
        return false
    end
    local cooling = self:_backendDownReason()
    if cooling and not opts.force then
        -- 冷却期内直接给结论，不再让用户白等一次超时
        self:notifyBackendDown(cooling)
        return false
    end
    if opts.connecting then self:showConnectingToast(addr) end
    BackendProbe.check(addr, opts.timeout, function(ok, reason)
        -- 探活有结论：先收起「正在连接…」过程卡，后续提示（失败卡 / 业务 UI）才不会被它盖住
        self:_hideConnectingToast()
        if not ok then
            -- quiet：调用方自己回显（测试管理页就地写一行），不弹全屏失败卡
            if not opts.quiet then self:notifyBackendDown(reason) end
            if type(opts.on_fail) == "function" then
                pcall(opts.on_fail, reason)
            end
            return
        end
        self:clearBackendDown()
        local ok_fn, err = pcall(fn)
        if not ok_fn then
            logger.warn("xread guarded task failed:", tostring(err))
            local body, hint = readable_error_parts(err)
            self:showInfo{ title = _("失败"), msg = body, note = hint }
            if type(opts.on_fail) == "function" then
                pcall(opts.on_fail, err)
            end
        end
    end)
    return true
end
--- 后台任务用：后端已知不可达就直接跳过（不弹窗、不卡 UI）
function XRead:_backendUsable()
    return self:_backendDownReason() == nil
end

function XRead:runQuiet(fn)
    Trapper:wrap(function()
        local ok, err = pcall(fn)
        Trapper:clear()   -- 清掉任务中可能弹出的进度框，避免残留遮挡
        if not ok then
            -- 任务中途抛错时调用方来不及走到自己的 finish_progress，
            -- 无按钮的进度卡会一直压在屏幕上；这里统一兜一次。
            pcall(function() ProgressToast.close() end)
            logger.warn("xread quiet task error:", tostring(err))
            local msg = tostring(err)
            if msg:find("后端返回", 1, true) then
                msg = msg:match("(后端返回[^|]+)") or msg
            end
            local body, hint = readable_error_parts(msg)
            self:showInfo{ title = _("失败"), msg = body, note = hint }
        end
    end)
end
-- ---------- 登录态持久化（0.6.106） ----------
-- token / secureKey / userNS 连同「地址 + 账号」一起写进设置。
-- 启动时只有地址和账号都相符才恢复：换后端地址或换账号，都不会拿旧 token 去打新服务器。
-- 这样第二次启动省掉一次 net_login（实测 0.86~2.66s，后端波动时更久）。
local AUTH_STATE_KEY = "auth_state"

function XRead:_persistAuthState()
    local c = self.client
    if not c or not c.accessToken then return end
    local rec = {
        token = c.accessToken,
        secureKey = c.secureKey,
        userNS = c.userNS,
        address = tostring(c.address or ""),
        username = tostring(c.username or self:getSetting("username", "") or ""),
    }
    self:saveSetting(AUTH_STATE_KEY, rec)
end

function XRead:_restoreAuthState()
    local rec = self:getSetting(AUTH_STATE_KEY)
    if type(rec) ~= "table" or not rec.token or rec.token == "" then return false end
    local address = tostring(self:getSetting("address", "") or "")
    local user = tostring(self:getSetting("username", "") or "")
    -- 归属校验：地址或账号任一不符，旧 token 一律作废，避免带着它打新服务器
    if tostring(rec.address or "") ~= address or tostring(rec.username or "") ~= user then
        return false
    end
    local c = self.client
    if not c then return false end
    c.accessToken = rec.token
    c.secureKey = rec.secureKey
    c.userNS = rec.userNS
    -- 恢复账号密码：token 万一失效，_reauthorize 要用它们静默重登
    c.username = user
    c.password = tostring(self:getSetting("password", "") or "")
    self._token_addr = address
    self._token_user = user
    return true
end

function XRead:_clearAuthState()
    -- 用官方 delSetting 显式删除（saveSetting(key, nil) 虽等价于删除，但语义不清）
    self.settings:delSetting(AUTH_STATE_KEY)
    self.settings:flush()
end

-- ---------- 登录 ----------

function XRead:ensureLogin()
    local user = self:getSetting("username", "")
    local pass = self:getSetting("password", "")
    local address = tostring(self:getSetting("address", "") or "")
    -- token 必须属于「当前地址 + 当前账号」。原来只判 token 非空：
    -- 换后端地址后仍带着旧服务器的 token → 全部接口 401 → 插件看起来"书架为空/目录为空"，
    -- 必须改一次设置或重启才恢复。
    local token_valid = self.client.accessToken ~= nil
        and self._token_addr == address
        and self._token_user == tostring(user)
    if token_valid then return true end
    if self.client.accessToken ~= nil then
        -- 归属不符：作废旧 token，走重新登录
        self.client.accessToken = nil
        self.client.secureKey = nil
        self.client.userNS = nil
        -- 持久化凭据也一起清掉，否则下次启动又恢复到这个不属于当前地址的 token
        pcall(function() self:_clearAuthState() end)
    end
    if user == "" or pass == "" then
        self:showInfo(_("请先在菜单中填写后端地址与账号密码"))
        return false
    end
    self.client.address = address
    local ok, err = pcall(function() self.client:login(user, pass) end)
    if not ok then
        local body, hint = readable_error_parts(err)
        self:showInfo{ title = _("登录失败"), msg = body, note = hint }
        return false
    end
    self._token_addr = address
    self._token_user = tostring(user)
    return true
end
-- 账号管理/设置页保存后统一同步登录态：
-- 用户名、密码或地址变了就清掉旧 token 并用新账号重登，换账号同时清掉旧书架缓存，
-- 否则首页/地址管理/封面下载/更新检查仍会带着上一个账号的 token 和用户名。
-- defer_login=true 时把 login 推迟到下一个事件循环：saveAndClose 里同步登录
-- （最长 12s）会让「点空白关闭设置页」看起来像假死。
function XRead:_syncCredentials(old_username, old_password, old_address, defer_login)
    local username = tostring(self:getSetting("username", "") or "")
    local password = tostring(self:getSetting("password", "") or "")
    local address = tostring(self:getSetting("address", "") or "")
    local changed = username ~= tostring(old_username or "")
        or password ~= tostring(old_password or "")
        or address ~= tostring(old_address or "")
    if not changed then return end
    -- 0.6.111：账号/地址切换窗口期标记。下面会清 token + 清书架缓存，而 saveAndClose
    -- 紧接着会刷新首页；若此时首页走「无缓存 → 探活 → 取书架失败」，会弹出误导性的
    -- 「首页加载失败 / 暂时取不到书架」，盖住真正的原因（账号密码错）。
    -- 置位期间 showHome 不再自行探活取书架；结论由 doLogin 给出（成功回填 / 失败提示账号密码）。
    self._auth_switching = true
    self.client.address = address
    self.client.username = username
    self.client.password = password
    self.client.accessToken = nil
    self.client.secureKey = nil
    self.client.userNS = nil
    self._token_addr = nil
    self._token_user = nil
    -- 旧 token 已作废：清掉持久化凭据，避免新账号登录前启动又恢复到旧账号的 token
    pcall(function() self:_clearAuthState() end)
    -- 换账号**或换服务器地址**都要清书架缓存：
    -- 只清用户名的情况，改地址后会继续显示上一个服务器的书架。
    if username ~= tostring(old_username or "") or address ~= tostring(old_address or "") then
        pcall(function() self.meta_cache:clearShelf() end)
    end

    local function doLogin()
        local ok, err = pcall(function() self.client:login(username, password) end)
        if not ok then
            -- 0.6.111：登录失败即解除切换标记，并给出明确的账号密码提示。
            -- 文案必须含「请检查用户名或密码」——用户改错账号保存时要能看懂是账号问题，
            -- 而不是被「首页加载失败 / 暂时取不到书架」这种网络误导文案盖住。
            -- 0.6.139：提示精简。原来正文是「账号已保存，但重新登录失败，请检查用户名或密码」，
            -- note 又把服务器原话「登录失败: 密码错误」整行贴上去 —— 同一件事说三遍。
            -- 现在固定一句结论，note 只留服务器原话去掉「登录失败:」前缀，当原因用。
            local body, hint = readable_error_parts(err)
            body = strip_error_prefix(body)
            self:showInfo{
                msg = _("账号已保存，登录失败，请检查用户名或密码"),
                note = (body ~= "" and body) or hint or nil,
            }
            self._auth_switching = nil
            return
        end
        self._token_addr = address
        self._token_user = username
        -- 换账号后上面清掉了书架缓存：这里主动拉一次新账号的书架回填，
        -- 否则每次进首页/书架都会走「探活 + 登录 + 全量拉取」慢路径（用户反馈的卡顿）。
        -- 走 runQuiet 后台通道（错峰、不冻结 UI），失败无声（pcall 已吞，离线时不影响首页）。
        UIManager:scheduleIn(0.35, function()
            self:runQuiet(function()
                local ok_shelf, books = pcall(function() return self.client:getBookshelf() end)
                if ok_shelf and type(books) == "table" and #books > 0 then
                    self.meta_cache:putShelf(books)
                    -- 缓存回填后再刷新首页：此时 showHome 能同步命中缓存重建，
                    -- 不会走无缓存的异步分支，也不会把窗口栈清空。
                    self:_refreshHomeIfOpen()
                end
                -- 0.6.111：无论回填成败都解除切换标记（失败也别让首页永远不探活）。
                self._auth_switching = nil
            end)
        end)
    end
    if defer_login then
        -- 先让设置页关掉、界面重绘完，再去登录
        UIManager:scheduleIn(0.3, function() pcall(doLogin) end)
    else
        doLogin()
    end
end
-- ---------- 菜单排序：把“阅读X”挪到微信读书下面 ----------
local function moveItemAfter(tab_item_table, key, after_key)
    if type(tab_item_table) ~= "table" then return false end
    for _i, tab in ipairs(tab_item_table) do
        if type(tab) == "table" then
            local key_pos, after_pos
            for j, item in ipairs(tab) do
                if type(item) == "table" then
                    if item.id == key then key_pos = j end
                    if item.id == after_key then after_pos = j end
                end
            end
            if key_pos then
                if after_pos and key_pos ~= after_pos + 1 then
                    local item = table.remove(tab, key_pos)
                    if key_pos < after_pos then after_pos = after_pos - 1 end
                    table.insert(tab, after_pos + 1, item)
                elseif not after_pos and key_pos ~= 1 then
                    -- 没找到参照项（比如微信读书没装）：放到这一页最前面
                    local item = table.remove(tab, key_pos)
                    table.insert(tab, 1, item)
                end
                return true
            end
        end
    end
    return false
end

function XRead:hookMenuOrder()
    local menu = self.ui and self.ui.menu
    if not menu or menu._xread_order_hooked then return end
    if type(menu.setUpdateItemTable) ~= "function" then return end
    menu._xread_order_hooked = true
    local orig = menu.setUpdateItemTable
    menu.setUpdateItemTable = function(m, ...)
        orig(m, ...)
        pcall(moveItemAfter, m.tab_item_table, "xread", "weread")
    end
end
-- ---------- 插件实例 ----------

function XRead:init()
    Perf.begin("plugin_init")
    Perf.mark("boot_begin")
    self.settings = LuaSettings:open(SETTINGS_FILE)
    -- 诊断日志分流器（0.6.136）：把插件里所有 logger.* 也按级别写进
    -- xread_debug.log。放在最前面：后面 init 里的每条日志都能被抓到。
    pcall(function() self:initLogTap() end)
    -- 开书进度条落点：核心默认画在 (0, margin) 左上角，宽 1/3 屏，加载超过 2s
    -- 就出现；开书慢的书写（首次只有一章正文）会让它长时间挂在首页左上角。
    -- 默认搬到屏幕中部，设置里可改成隐藏。替换的是 ReaderRolling 的类方法，
    -- 装一次即对本进程所有阅读器实例生效（失败只记日志，不影响开书）。
    pcall(function()
        EngineProgress.install(self.openProgressMode and self:openProgressMode() or "center")
        if Autotest.enabled() then
            Autotest.log("open_progress mode=" .. tostring(EngineProgress.get_mode())
                .. " installed=" .. tostring(EngineProgress.installed()))
        end
    end)
    -- 正文简繁转换模式（none / s 转简体 / t 转繁体）：拼正文时按这个模式转字
    SHARED.zh_mode = tostring(self:getSetting("zh_convert", "none") or "none")
    util.makePath(BOOK_DIR)
    -- 第三个参数是延迟 client getter：封面鉴权参数在本地书取图时才需要，
    -- 此时 SHARED.client 已由下面的 init 流程创建并登录。
    self.cover_cache = CoverCache:new(BOOK_DIR .. "/covers",
        self:getSetting("address", "http://192.168.31.51:7777"),
        function() return SHARED.client end)
    self.chapter_cache = ChapterCache:new(BOOK_DIR .. "/chapters")
    -- 0.6.116：缓存写入（含上一章预缓存 / 后台补章子进程）后主动通知目录页刷新灰底，
    -- 让目录样式严格跟随缓存，而不依赖 1.5s 轮询。
    ChapterCache.setOnPut(function(_book, _index)
        self:_notifyCatalogCache()
    end)
    SHARED.catalog_cache_notify = function() self:_notifyCatalogCache() end
    self.meta_cache = MetaCache:new(BOOK_DIR .. "/meta")
    local address = self:getSetting("address", "http://192.168.31.51:7777")
    if not SHARED.client then
        SHARED.client = Client:new(address)
    else
        SHARED.client.address = address
    end
    self.client = SHARED.client
    SHARED.settings = self.settings
    -- 0.6.106 token 持久化：client 是纯网络层，把「登录/自愈成功后写回设置」
    -- 的回调注入进来（autotest 里独立 new 的 client 不带这个回调，不污染设置）。
    self.client.auth_sink = function() self:_persistAuthState() end
    -- 启动时恢复上次登录态：地址+账号都相符才恢复，省掉一次同步 net_login。
    -- 恢复失败（首装/换账号）保持 client 无 token，后续 ensureLogin 会正常登录并写回。
    pcall(function() self:_restoreAuthState() end)
    self.ui.menu:registerToMainMenu(self)
    self:hookMenuOrder()
    -- 阅读器实例：登记当前打开的文件，让后台缓存知道“书还开着”
    if self.ui.document then
        SHARED.ui = self.ui
        SHARED.open_path = self.ui.document.file
        if SHARED.txt_path == self.ui.document.file then disableEndPopup() end
        self:setupCenterTap()
        -- 阅读器内自动演验收注入（XREAD_AUTOTEST_FLOW=panel|shelf|catalog 等）已外移到
        -- xread/autotest_flows.lua。
        -- 仅在这些环境变量存在时产生动作；返回 true 时按原逻辑退出 init。
        local AutotestFlows = require("xread.autotest_flows")
        if AutotestFlows.run{
            self = self, SHARED = SHARED, Autotest = Autotest,
            BookExport = BookExport, ConfirmBox = ConfirmBox, Event = Event,
            MessageBox = MessageBox, ProgressToast = ProgressToast,
            UIManager = UIManager, T = T, _ = _, hotReload = hotReload,
            lfs = lfs, logger = logger, util = util,
        } then return end
    end
    -- 上次异常退出可能没来得及还原“文档结束”动作，这里补一下
    local leftover = self.settings:readSetting("_prev_end_action")
    if leftover and G_reader_settings then
        SHARED.prev_end_action = leftover
        restoreEndPopup()
    end
    SHARED.fm = self
    -- 「更多 → 首页管理」：开机后按设置自动进入 我的首页 / 我的书架 / 原生界面
    pcall(function() self:applyBootTarget() end)
    -- 冷启动预热：开机空闲时把书架缓存读进内存（只读本地文件，不联网）
    pcall(function() self:warmup() end)
    -- 仅开发验收用：XREAD_AUTOTEST=shelf|open 自动打开书架/第一本书
    -- 注意这里必须取**字符串**（"home"/"shelf"/"open"/"opentime"）：下面全是
    -- `autotest == "home"` 这类比较，而 Autotest.enabled() 只返回 boolean，
    -- 用它会让所有分支静默失配，自动用例停在原生文件管理器直到超时。
    local autotest = os.getenv("XREAD_AUTOTEST")
    if autotest == "" then autotest = nil end
    if os.getenv("XREAD_AUTOTEST_ONCE") == "1" then
        -- 只跑一次（返回书架会重建 FileManager，避免又自动开书）
        local flag = "/tmp/xread_autotest_once"
        if lfs.attributes(flag, "mode") == "file" then autotest = nil end
        local f = io.open(flag, "w"); if f then f:write("1"); f:close() end
    end
    -- 验收脚本可延后几秒再自动进入：启动瞬间进入会被 FileManager 的首帧盖住
    local autotest_delay = tonumber(os.getenv("XREAD_AUTOTEST_DELAY") or "0") or 0

    local function autotest_go(fn)
        if autotest_delay > 0 then
            UIManager:scheduleIn(autotest_delay, fn)
        else
            UIManager:nextTick(fn)
        end
    end
    if autotest == "home" then
        autotest_go(function()
            self:openHome()
            Autotest.log("mode=home done")
            -- Batch 4 诊断：合并器计数与内存档位直接进日志，自动用例和真机
            -- 都能据此确认「去抖/额度」是否真的生效（e-ink 耗时在 WSL 测不出）
            Autotest.log("perf " .. Repaint.stats_line())
            Autotest.log("memory " .. require("xread.miui.memory").describe())
            -- 首页上下文的验收 flow（书架/布局/旋转/搜索），不依赖已开书
            local home_flow = os.getenv("XREAD_AUTOTEST_FLOW")
            if home_flow and home_flow ~= "" then
                self:_runHomeAutotestFlow(home_flow)
            end
        end)
    elseif autotest == "update" then
        -- 在线热更新全流程验收：依赖 XREAD_UPDATER_URL 指向测试更新服务
        -- （列目录挑最新 zip -> 下载 -> 解压增量替换 -> 校验本地版本 -> 退出）
        autotest_go(function()
            Trapper:wrap(function()
                local ok, updater = pcall(function()
                    -- webdav 模式需要真实 address + 登录 token；raw 模式（XREAD_UPDATER_URL）不需要
                    local st = LuaSettings:open(SETTINGS_FILE)
                    local addr = tostring(st:readSetting("address") or "http://192.168.31.51:7777")
                    local c = Client:new(addr)
                    pcall(function()
                        c:login(tostring(st:readSetting("username") or ""),
                            tostring(st:readSetting("password") or ""))
                    end)
                    return require("xread/updater"):new{ client = c }
                end)
                if not ok then
                    Autotest.log("update init failed: " .. tostring(updater))
                    UIManager:quit()
                    return
                end
                local ok_check, manifest, info = pcall(function() return updater:check() end)
                if not ok_check then
                    Autotest.log("update check failed: " .. tostring(manifest))
                    UIManager:quit()
                    return
                end
                Autotest.log("update check: local=" .. tostring(info.local_version)
                    .. " remote=" .. tostring(info.remote_version)
                    .. " newer=" .. tostring(info.newer)
                    .. " total=" .. tostring(info.total)
                    .. " skipped=" .. tostring(info.skipped)
                    .. " via=" .. tostring(info.via))
                local changed, skipped = 0, info.skipped
                if info.newer then
                    local ok_apply, c, s = pcall(function()
                        return updater:apply(manifest, function(done, total, path)
                            Autotest.log("update file " .. tostring(done)
                                .. "/" .. tostring(total) .. " " .. tostring(path))
                        end)
                    end)
                    if not ok_apply then
                        Autotest.log("update apply failed: " .. tostring(c))
                        UIManager:quit()
                        return
                    end
                    changed, skipped = c, s
                end
                Autotest.log("update applied: changed=" .. tostring(changed)
                    .. " skipped=" .. tostring(skipped)
                    .. " local_version_now=" .. tostring(updater:getLocalVersion()))
                Autotest.log("mode=update done")
                UIManager:quit()
            end)
        end)
    elseif autotest == "localupdate" then
        -- 本地包热更新验收：把规范命名的 zip/tar.gz/tgz 放到插件目录内，
        -- checkLocal 自动发现并安装（不联网）
        autotest_go(function()
            self:runQuiet(function()
                local updater = require("xread/updater"):new{ client = self.client }
                local manifest, info = updater:checkLocal()
                if not manifest then
                    Autotest.log("localupdate: no newer local package")
                    UIManager:quit()
                    return
                end
                Autotest.log("localupdate check: local=" .. tostring(info.local_version)
                    .. " remote=" .. tostring(info.remote_version)
                    .. " newer=" .. tostring(info.newer)
                    .. " via=" .. tostring(info.via))
                local ok_apply, changed, skipped = pcall(function()
                    return updater:applyLocalPackage(manifest, function() end)
                end)
                if not ok_apply then
                    Autotest.log("localupdate apply failed: " .. tostring(changed))
                    UIManager:quit()
                    return
                end
                Autotest.log("localupdate applied: changed=" .. tostring(changed)
                    .. " skipped=" .. tostring(skipped)
                    .. " local_version_now=" .. tostring(updater:getLocalVersion()))
                Autotest.log("mode=localupdate done")
                UIManager:quit()
            end)
        end)
    elseif autotest == "updateui" then
        -- UI 链路验收：检查更新 → 唯一确认框（更新并重启）→ 安装进度 → 自动重启
        -- 前置：插件目录内放一个更高版本的本地包；确认框由测试脚本点击
        autotest_go(function()
            Autotest.log("mode=updateui start")
            self:checkForUpdateInteractive()
        end)
    elseif autotest == "healthui" then
        -- UI 验收：测试连接的成功/失败回执长什么样
        autotest_go(function()
            Autotest.log("mode=healthui start")
            self:testConnection()
        end)
    elseif autotest == "shelfback" then
        -- 验收：首页 → 书架 → 点返回，是否真的回到首页（且首页只有一份）
        autotest_go(function()
            self:runQuiet(function()
                if not self:ensureLogin() then return end
                local books = self.client:getBookshelf()
                if not books or #books == 0 then return end
                self:showHome(1)
                UIManager:scheduleIn(3, function()
                    self:openShelf()
                    UIManager:scheduleIn(4, function()
                        local shelf = SHARED.shelf_view
                        Autotest.log("shelfback: shelf_open="
                            .. tostring(shelf ~= nil and not shelf._miu_closed))
                        if shelf then pcall(function() shelf:_back() end) end
                        UIManager:scheduleIn(3, function()
                            local home = self._home_view
                            Autotest.log("shelfback: home_alive="
                                .. tostring(home ~= nil and not home._miu_closed)
                                .. " shelf_closed=" .. tostring(SHARED.shelf_view == nil))
                            Autotest.log("mode=shelfback done")
                        end)
                    end)
                end)
            end)
        end)
    elseif autotest == "opentime" then
        -- 验收：开书耗时（XREAD_AUTOTEST_ENTRY=home|shelf），用于对比两个入口
        autotest_go(function()
            self:runQuiet(function()
                if not self:ensureLogin() then return end
                local books = self.client:getBookshelf()
                if not books or #books == 0 then return end
                books = BookFilter.filterReadable(books)
                local want = os.getenv("XREAD_AUTOTEST_BOOK")
                local pick = books[1]
                for _i, b in ipairs(books) do
                    if want and want ~= "" and tostring(b.name or ""):find(want, 1, true) then
                        pick = b
                        break
                    end
                end
                local entry = os.getenv("XREAD_AUTOTEST_ENTRY") or "shelf"
                if entry == "home" then
                    self:showHome(1)
                else
                    self:showBookshelf(1, books)
                end
                UIManager:scheduleIn(4, function()
                    Autotest.log("opentime: entry=" .. entry
                        .. " book=" .. tostring(pick.name) .. " t0=" .. autotest_now())
                    self:openBook(pick)
                end)
            end)
        end)
    elseif autotest == "shelf" or autotest == "open" then
        autotest_go(function()
            self:runQuiet(function()
                if not self:ensureLogin() then return end
                local books = self.client:getBookshelf()
                if not books or #books == 0 then return end
                -- 「这本是不是漫画」：漫画章节最常见的写法是「第N话」，
                -- 打开的是 .cbz 而不是 .html。没有章节名的（None）按小说算。
                local function looks_comic(b)
                    local t = tostring(b and b.latestChapterTitle or "")
                    return t:find("话", 1, true) ~= nil or t:find("話", 1, true) ~= nil
                end
                if autotest == "shelf" then
                    -- 验收用：把 XREAD_AUTOTEST_BOOK 指定的书排到第一格。
                    -- 触点固定是 (110,300)，书架一换顺序就撞上书源挂掉的书，
                    -- 三次重试全耗在「目录超时」上，最后被 240s 上限杀掉（用例假失败）。
                    local want_shelf = os.getenv("XREAD_AUTOTEST_BOOK")
                    local pick_shelf
                    if want_shelf and want_shelf ~= "" then
                        for bi = 1, #books do
                            if books[bi].name and tostring(books[bi].name):find(want_shelf, 1, true) then
                                pick_shelf = bi
                                break
                            end
                        end
                    end
                    -- 指定的书可能已被移出书架（用例会因此撞上书源挂掉的书，
                    -- 三次重试全耗在「目录超时」上，最后被 240s 上限杀掉）。
                    -- 退化策略：取前几本里第一本目录能取到的，**优先小说**——
                    -- 漫画打开的是 .cbz，14_full_flow_touch 这类按 .html 断言正文的
                    -- 用例会假失败；「第N话」是漫画章节最常见的写法。
                    if not pick_shelf then
                        local passes = { true, false }   -- 先只挑小说，实在没有再看漫画
                        for _p, novel_only in ipairs(passes) do
                            if pick_shelf then break end
                            for bi = 1, math.min(#books, 4) do
                                if not (novel_only and looks_comic(books[bi])) then
                                    local ok_ch, ch = pcall(function() return self.client:getChapterList(books[bi]) end)
                                    if ok_ch and type(ch) == "table" and #ch > 0 then
                                        pick_shelf = bi
                                        break
                                    end
                                end
                            end
                        end
                    end
                    if pick_shelf and pick_shelf ~= 1 then
                        books[1], books[pick_shelf] = books[pick_shelf], books[1]
                    end
                    Autotest.log("shelf_pick first=" .. tostring(books[1].name))
                    self:showBookshelf(1, books)
                    Autotest.log("mode=shelf done")
                else
                    -- 可用 XREAD_AUTOTEST_BOOK 指定书名子串，避免测试撞上坏书/漫画
                    local want = os.getenv("XREAD_AUTOTEST_BOOK")
                    local pick = tonumber(os.getenv("XREAD_AUTOTEST_BOOK_IDX") or "0") or 0
                    -- XREAD_AUTOTEST_KIND=comic|novel：不指定书名时决定优先挑哪一类。
                    -- 漫画用例（44）书架里不一定还有那本漫画，硬写书名会退化到小说、
                    -- 拿不到 comic_chapter 日志 → 用例假失败。
                    local kind = tostring(os.getenv("XREAD_AUTOTEST_KIND") or ""):lower()
                    if Autotest.enabled() then
                        Autotest.logf("open_want=%s books=%d first=%s kind=%s",
                            tostring(want), #books, tostring(books[1] and books[1].name),
                            kind ~= "" and kind or "-")
                    end
                    if want and want ~= "" then
                        for bi = 1, #books do
                            if books[bi].name and tostring(books[bi].name):find(want, 1, true) then
                                pick = bi
                                break
                            end
                        end
                    end
                    local order = {}
                    if pick > 0 then
                        order[1] = pick
                        for bi = 1, math.min(#books, 8) do
                            if bi ~= pick then order[#order + 1] = bi end
                        end
                    else
                        -- 没指定书，或指定的书已经被移出书架：**默认优先小说**。
                        -- 书架上第一本常常是漫画（打开的是 .cbz），按 .html 断言正文的
                        -- 用例（02/14/22…）会因此假失败；「第N话」判断漫画。
                        -- XREAD_AUTOTEST_KIND=comic 时反过来：漫画用例必须有漫画。
                        local novels, comics = {}, {}
                        for bi = 1, math.min(#books, 8) do
                            if looks_comic(books[bi]) then
                                comics[#comics + 1] = bi
                            else
                                novels[#novels + 1] = bi
                            end
                        end
                        local first_group, second_group = novels, comics
                        if kind == "comic" then
                            first_group, second_group = comics, novels
                        end
                        for _i, bi in ipairs(first_group) do order[#order + 1] = bi end
                        for _i, bi in ipairs(second_group) do order[#order + 1] = bi end
                        if Autotest.enabled() then
                            Autotest.logf("open_order novels=%d comics=%d kind=%s",
                                #novels, #comics, kind ~= "" and kind or "-")
                        end
                    end
                    for _, bi in ipairs(order) do
                        local ok, chapters = pcall(function()
                            return self.client:getChapterList(books[bi])
                        end)
                        if Autotest.enabled() then
                            Autotest.logf("open_try idx=%d name=%s comic=%d ok=%s n=%s",
                                bi, tostring(books[bi].name), looks_comic(books[bi]) and 1 or 0,
                                tostring(ok),
                                tostring(ok and type(chapters) == "table" and #chapters or -1))
                        end
                        if ok and chapters and #chapters > 0 then
                            self:openAtChapter(books[bi], chapters,
                                math.max(1, math.min((tonumber(books[bi].durChapterIndex) or 0) + 1, #chapters)))
                            Autotest.log("mode=open done")
                            return
                        end
                    end
                end
            end)
        end)
    elseif autotest == "progressbar" then
        -- 验收：开书进度条落点（不依赖后端与真实开书，直接驱动
        -- ReaderRolling.showEngineProgress）。依次在 4 个百分比上画一次，
        -- 再由导帧插桩导出屏幕缓冲，最后切 hide 验证「一点也不画」。
        autotest_go(function()
            local ok, rolling = pcall(require, "apps/reader/modules/readerrolling")
            if not ok or type(rolling) ~= "table" then
                Autotest.log("progressbar: readerrolling missing")
                UIManager:quit()
                return
            end
            local function geom_str(g)
                if not g then return "nil" end
                return string.format("x=%d y=%d w=%d h=%d label_h=%d mode=%s",
                    g.x, g.y, g.w, g.h, g.label_h, tostring(g.mode))
            end
            EngineProgress.install("center")
            EngineProgress.initial_delay = 0
            EngineProgress.update_delay = 0
            Autotest.log("progressbar installed=" .. tostring(EngineProgress.installed()))
            local steps = { .15, .45, .75, 1 }
            for i, p in ipairs(steps) do
                UIManager:scheduleIn(.7 * (i - 1), function()
                    pcall(function() rolling.showEngineProgress({}, p) end)
                    Autotest.logf("progress_center p=%.2f screen=%dx%d geom=%s", p,
                        Screen:getWidth(), Screen:getHeight(),
                        geom_str(EngineProgress.debug_geom()))
                end)
            end
            local wait_s = .7 * #steps + .4
            UIManager:scheduleIn(wait_s, function()
                -- 对照：走核心原实现（左上角）。同一个 fake self 连续调用会被
                -- 核心自己的 2s 首次延迟挡住，这里把节流时间点预置成 0 直接画。
                EngineProgress.set_mode("native")
                pcall(function()
                    rolling.showEngineProgress(
                        { ui = { document = {} }, engine_progress_update_not_before = 0 }, .45)
                end)
                Autotest.logf("progress_native screen=%dx%d", Screen:getWidth(), Screen:getHeight())
            end)
            UIManager:scheduleIn(wait_s + .6, function()
                EngineProgress.set_mode("hide")
                pcall(function() rolling.showEngineProgress({}, .5) end)
                Autotest.log("progress_hide geom=" .. geom_str(EngineProgress.debug_geom()))
                Autotest.log("mode=progressbar done")
                UIManager:quit()
            end)
        end)
    end
    Perf.finish("plugin_init")
    Perf.watchdog()
end
-- ---------- 主菜单 ----------

function XRead:addToMainMenu(menu_items)
    -- 只保留一个「阅读X」入口：点开直接弹功能页（与原「阅读X · 更多」一致），不再单列「更多」
    menu_items.xread = {
        text = _("阅读X"),
        sorting_hint = "tools",
        sub_item_table = {
            {
                text = _("我的首页"),
                callback = function() self:openHome() end,
            },
            {
                text = _("我的书架"),
                callback = function() self:openShelf() end,
            },
            {
                text = _("地址管理"),
                callback = function() self:showServerManage() end,
            },
            {
                text = _("账号管理"),
                callback = function() self:showAccountManage() end,
            },
            -- 0.6.121：测试管理入口唯一收口到这里——位置紧贴「关于本机」之上，
            -- 抽屉内含「测试连接开关」+「调试日志开关」（原「测试连接」已收纳）。
            -- 「更多」面板里不再重复列这份入口。
            {
                text = _("测试管理"),
                callback = function() self:showTestManage() end,
            },
            {
                text = _("关于本机"),
                callback = function() self:showAboutPanel() end,
            },
        },
    }
    -- 0.6.141：记下这份子项表，首页点标题时用它把菜单直接落进「阅读X」这一层
    -- （feature_home.lua 的 _enterXReadMenuLevel 按这张表和文本定位那一行）。
    self._xreadMenuSub = menu_items.xread.sub_item_table
    self._xreadMenuText = menu_items.xread.text
end
-- 测试连接：成功回报「地址 + 耗时」，失败回报原因（脱敏截断）
-- 菜单和验收脚本共用这一条路径，避免两处逻辑漂移
-- opts.quiet      = true 时不弹回执/不弹「正在连接」过程卡（测试管理页就地回显）
-- opts.on_result  = function(ok, short, full, note)：无论成败都会回调一次
function XRead:testConnection(opts)
    opts = opts or {}
    local on_result = opts.on_result
    local quiet = opts.quiet == true
    local addr = display_address(self:backendAddress())
    local t0 = now_ms()
    -- 统一回执出口：面板拿 short（一行内放得下），独立调用走弹窗拿 full+note
    local function report(ok, short, full, note)
        if type(on_result) == "function" then
            pcall(on_result, ok, short, full, note)
        end
        if quiet then return end
        if note then
            self:showInfo{ msg = full, note = note }
        else
            self:showInfo(full)
        end
    end
    -- 先做 2.5s 的可达性探测：地址/端口不通时立刻给结论，
    -- 不再让界面卡在同步 health 请求上等到超时。
    local started = self:withBackend(function()
        local ok, res = pcall(function() return self.client:health({ timeout = 3 }) end)
        local ms = math.floor(now_ms() - t0 + 0.5)
        local good = ok and type(res) == "table" and res.isSuccess ~= false
        if good then
            logger.info("xread health ok", ms, "ms")
            self:dlog("test_conn", "OK addr=%s ms=%s", tostring(addr), tostring(ms))
            -- 连接成功：立刻把顶部「已断开」纠正为「已连接」，别等下一轮心跳。
            -- 原来只弹提示，头部要等 60s 一轮的心跳或手动刷新才变，于是出现
            -- 「弹窗说已连接、顶部却显示已断开」的矛盾。
            self._health_ok = true
            self:clearBackendDown()
            pcall(function() ActivityStatus.setBase(_("已连接"), true) end)
            -- 成功也给回执：结论 + 地址 + 耗时，能判断是否连错了机器
            report(true,
                T(_("已连接 · %1 ms"), tostring(ms)),
                T(_("已连接：%1（%2 ms）"), addr, tostring(ms)))
            if Autotest.enabled() then Autotest.log("health_ok") end
            return
        end
        local reason
        if not ok then
            reason = tostring(res)
        elseif type(res) == "table" then
            reason = tostring(res.errorMsg or "")
        else
            reason = ""
        end
        if reason == "" then reason = _("后端无响应") end
        reason = readable_error(reason)
        logger.warn("xread health failed:", reason)
        self:dlogw("test_conn", "FAIL addr=%s reason=%s", tostring(addr), tostring(reason))
        -- 端口通了但服务不健康：也进冷却，避免反复等
        self:markBackendDown(reason)
        report(false,
            T(_("连接失败：%1"), reason),
            T(_("连接失败：%1"), addr), reason)
    end, { force = true, timeout = 2.5, connecting = not quiet, quiet = quiet,
           on_fail = function(reason)
               -- 探活就没通：同样要给面板一个结论（原来只弹「后端不可达」卡）
               report(false,
                   T(_("连接失败：%1"), tostring(reason)),
                   T(_("连接失败：%1"), addr), tostring(reason))
           end })
    if started == false then
        -- 没填地址就没探活：别让面板一直停在「正在检测」
        report(false, T(_("连接失败：%1"), _("未设置后端地址")),
            _("还没有设置后端地址"))
    end
end

-- ---------- 主菜单 ----------

function XRead:openShelf()
    -- 书架会盖在首页上面（返回时能瞬间回家）：先停首页心跳，
    -- 否则它每 30s 发一次 health（同步阻塞，最长 3s）会拖慢书架上的点书
    self:_stopHomeTicker()
    -- 缓存优先：本地书架先秒开，网络刷新放到后台，不阻塞界面
    local ttl = tonumber(self:getSetting("shelf_cache_ttl", "300")) or 300
    if os.getenv("XREAD_SHELF_CACHE") == "0" then ttl = 0 end
    local cached = self.meta_cache:getShelf(ttl)
    if cached then
        self:showBookshelf(self._shelf_page or 1, cached)
        -- 节流：缓存仍在 TTL 内时不必每次进书架都打一次全量 getBookshelf。
        -- 反复进出会排队多个同步请求（每个 12s 超时），点书就变慢。
        local last = self._shelf_refresh_at or 0
        if os.time() - last >= 60 then
            self._shelf_refresh_at = os.time()
            self:_refreshShelfInBackground()
        end
        return
    end
    -- 本地没有可用书架缓存：这是唯一必须等网络的路径，
    -- 先探活（2.5s、不冻结 UI），地址不通时直接提示，不再卡到 socket 超时。
    self:withBackend(function()
        self:runQuiet(function()
            if self:ensureLogin() then
                self:showBookshelf()
            else
                -- 书架没打开：把刚停掉的首页心跳放回去，别让首页时钟一直停着
                local home = self._home_view
                if home and not home._miu_closed then self:_startHomeTicker(home) end
            end
        end)
    end)
end
-- 后台静默刷新书架元数据：只写缓存，不重建当前界面（避免点书/翻页时被闪掉）
function XRead:_refreshShelfInBackground()
    -- 错峰：书架刚显示时用户可能马上点书，刷新延后 2s；
    -- 超时由 xread/http_client 统一给（默认 12s），不再动全局 http.TIMEOUT
    self:_scheduleNetJob(2, function()
        if not self.client.accessToken then return end
        -- 已经在开书就别抢网络：开书用的也是同步请求，会互相等
        if self._opening_book or SHARED.open_path then return end
        if self:_uiHasOverlay() then return end
        local ok, books = pcall(function() return self.client:getBookshelf() end)
        if ok and books and #books > 0 then
            self.meta_cache:putShelf(books)
            logger.info("xread shelf refreshed in background")
        end
    end)
end
-- 后台取一本书的章节目录并写缓存（错峰调度用；失败无声，下次再补）。
-- 网络请求放到 fork 子进程里：getChapterList 最长 30s+重试，原来在主线程
-- 同步跑会把「返回首页后点更多/翻页/点书」冻结到请求结束。子进程直接写
-- meta_cache 的磁盘 JSON（父子进程共享文件系统），主线程只需非阻塞轮询回收。
-- ---------- 目录预取的并发与取消（0.6.151 / D20） ----------
-- 目录预取（_bgFetchChapters）在 fork 里跑 getChapterList，最长 30s+重试。
-- 原来只校验「排队代次」：已经 fork 出去的请求不受开书影响，用户点书后
-- 后台还有最多 4 个 fork 在抢同一条 HTTP/socket，真机上表现为「点书更慢、
-- 开书后首屏等更久」，500MB 设备还会被并发内存放大拖垮。
-- 现在：① 同时在途最多 2 个；② 开书瞬间把在途的 terminate + waitpid 回收。
local BG_DIR_PREFETCH_MAX = 2

function XRead:_bgDirPrefetchCount()
    local t = SHARED._bg_dir_pids
    local n = 0
    if t then for _ in pairs(t) do n = n + 1 end end
    return n
end

--- 取消所有在途的目录预取子进程（开书/删书/退出插件时调）。
-- 子进程只写 meta_cache 的 JSON（原子写，D9），中途终止不会写坏缓存。
function XRead:_cancelBgDirPrefetch(reason)
    local t = SHARED._bg_dir_pids
    if not t then return 0 end
    local n = 0
    for pid in pairs(t) do
        n = n + 1
        pcall(ffiutil.terminateSubProcess, pid)
        if reapSubProcessAsync then pcall(reapSubProcessAsync, pid, 1) end
    end
    SHARED._bg_dir_pids = {}
    if n > 0 then self:dlog("prefetch_dir", "cancel n=%d reason=%s", n, tostring(reason)) end
    return n
end

-- @param refresh 1 = 让后端重新抓目录（慢，实测漫画 21s+）；默认 0 吃后端缓存
function XRead:_bgFetchChapters(book, delay, refresh)
    -- 记下排队时的代次：开书/重建页面会 +1，排队的预取自动作废
    local gen = self._prefetch_generation or 0
    self:_scheduleNetJob(delay, function()
        if (self._prefetch_generation or 0) ~= gen then return end
        if SHARED.open_path or self._opening_book then return end
        if not self.client.accessToken then return end
        -- 弹层正开着（更多/设置/账号等）时再确认一次
        if self:_uiHasOverlay() then return end
        -- 0.6.151（D20）：在途 fork 够了就跳过本轮，别把 4 条 30s 请求堆在一起
        if self:_bgDirPrefetchCount() >= BG_DIR_PREFETCH_MAX then
            self:dlogd("prefetch_dir", "skip book=%s reason=inflight", tostring(book and book.name))
            return
        end
        local client, cache = self.client, self.meta_cache
        local b = book
        Perf.begin("prefetch_fork")
        local ok_fork, pid = pcall(ffiutil.runInSubProcess, function()
            local ok, chapters = pcall(function()
                return client:getChapterList(b, { refresh = refresh })
            end)
            if ok and type(chapters) == "table" and #chapters > 0 then
                pcall(function() cache:putChapters(b, chapters) end)
            end
        end, false)
        Perf.finish("prefetch_fork")
        if not (ok_fork and type(pid) == "number") then
            logger.warn("xread prefetch fork failed:", tostring(pid))
            return
        end
        -- 非阻塞轮询；isSubProcessDone(pid,false) 内部 waitpid(WNOHANG)，
        -- 子进程一退出就顺手回收，不产生僵尸。失败无声，下次再补。
        -- 0.6.151（D20）：登记在途 pid，开书时统一取消；轮询收尾时注销。
        SHARED._bg_dir_pids = SHARED._bg_dir_pids or {}
        SHARED._bg_dir_pids[pid] = book and tostring(book.name or "") or "?"
        local function poll()
            Perf.phase("prefetch_poll")
            if not ffiutil.isSubProcessDone(pid, false) then
                UIManager:scheduleIn(0.3, poll)
                return
            end
            if SHARED._bg_dir_pids then SHARED._bg_dir_pids[pid] = nil end
            if Autotest.enabled() then
                Autotest.log("prefetch chapters done")
            end
            logger.info("xread prefetched chapters for", tostring(book.name))
        end
        UIManager:scheduleIn(0.3, poll)
    end)
end
-- 书架/首页显示后预取当前页书籍的章节目录，点书秒开：
-- 最近在读那本立即取；同页其余书籍错峰补（目录缓存过期也刷新）
function XRead:_prefetchRecentChapters(books, visible)
    if os.getenv("XREAD_NO_PREFETCH") == "1" then return end
    -- 新一代预取：上一轮排队中但还没发的请求全部作废（页面已换）
    self._prefetch_generation = (self._prefetch_generation or 0) + 1
    local target
    -- 挑「最近在读」的书预取目录：按最后阅读时间，而不是章节号。
    -- 用章节号会把读到很后面但早已弃掉的书当成优先目标。
    for _, b in ipairs(books) do
        local dur = tonumber(b.durChapterIndex) or 0
        if dur > 0 then
            local bt = tonumber(b.durChapterTime) or 0
            local tt = tonumber(target and target.durChapterTime) or 0
            if not target or bt > tt
                or (bt == tt and dur > (tonumber(target.durChapterIndex) or 0)) then
                target = b
            end
        end
    end
    local ttl = tonumber(self:getSetting("chapter_cache_ttl", "1800")) or 1800
    -- 只问「新不新」，不把章节数组解出来：这一步在首页每次进入都会跑，
    -- 全量解码 4 本书 ≈ 90ms + 8MB 临时堆，而它的结论只是一个布尔值。
    if target and not self.meta_cache:hasFreshChapters(target, ttl) then
        self:_bgFetchChapters(target, 0.5)
    end
    -- 其余可见书籍错峰预取目录（限制数量，避免一次进页面拉太多）
    local n = 0
    for _, b in ipairs(visible or {}) do
        -- 最多补 3 本、间隔 2.5s：每次预取都是一个 fork，500MB 设备上
        -- 排 6 本会在进书架那几秒里连续 fork + 并发 HTTP，反而拖慢点书。
        if b ~= target and n < 3 then
            n = n + 1
            if not self.meta_cache:hasFreshChapters(b, ttl) then
                self:_bgFetchChapters(b, 1.5 + n * 2.5)
            end
        end
    end
end

-- ---------- 冷启动预热 ----------
-- 开机后 FileManager 首帧画完、用户还在看文件列表的这几秒，先把「必然要用」的
-- 本地数据读进内存，等用户第一次点「我的首页」时不用再解一遍 JSON。
-- 这里**不发任何网络请求**：开机抢网络会让第一次进首页反而更慢，也白耗电。
-- 内存代价只有一份书架副本（几十 KB，MetaCache 里单份持有，不随次数增长）。
function XRead:warmup()
    if self._warmed then return end
    self._warmed = true
    UIManager:scheduleIn(3, function()
        Perf.begin("warmup")
        pcall(function() self.meta_cache:warm() end)
        Perf.finish("warmup")
    end)
end

-- ---------- 第二步：miuread 首页 → xread/feature_home.lua ----------
require("xread.feature_home").install{
    XRead = XRead,
    SHARED = SHARED,
    BackendProbe = BackendProbe,
}

-- ---------- 书架 ----------

function XRead:prepareCovers(books, first, last, layout, skip_download)
    local UI = require("ui/trapper")
    local cover_paths = {}
    local total = last - first + 1
    local done = 0
    for i = first, last do
        local book = books[i]
        local path = self.cover_cache:pathFor(book, layout.cover_w, layout.cover_h)
        local src = self.cover_cache:sourceFor(book)
        if not path and not skip_download and src then
            done = done + 1
            logger.dbg("xread cover fetch", tostring(done), "/", tostring(total))
            local ok, p = pcall(function()
                return self.cover_cache:fetchAndStore(book, src,
                    layout.cover_w, layout.cover_h)
            end)
            if ok and p then path = p end
        end
        if path then cover_paths[book] = path end
    end
    UI:clear()
    return cover_paths
end
-- 封面异步抓取：网络段（最长 8s）放 fork 子进程里跑，写原始字节到临时文件；
-- 主线程只轮询回收 + 本地解码 + 回调，彻底消除封面下载对 UI 线程的阻塞。
-- @param callback function(path|nil) 完成后回调（一定在主线程）
function XRead:_fetchCoverAsync(book, max_w, max_h, callback)
    local cc = self.cover_cache
    if not cc or not book then
        if callback then callback(nil) end
        return
    end
    -- 已有缓存直接命中，不 fork
    local existing = cc:pathFor(book, max_w, max_h)
    if existing then
        if callback then callback(existing) end
        return
    end
    if not cc:sourceFor(book) then
        if callback then callback(nil) end
        return
    end
    -- 近期已确认取不到（AVIF / 书源 404）：别再 fork 一个子进程白跑
    if cc:recentlyFailed(book, max_w, max_h) then
        if callback then callback(nil) end
        return
    end
    -- 主线程维护的 inflight 去重：封面队列与重试循环可能同时瞄同一张图
    self._cover_inflight = self._cover_inflight or {}
    local key = cc:keyFor(book, max_w, max_h)
    if self._cover_inflight[key] then
        if callback then callback(nil) end
        return
    end
    self._cover_inflight[key] = true
    local raw = cc:rawTempPath(book, max_w, max_h)
    Perf.begin("cover_fork")
    local ok_fork, pid = pcall(ffiutil.runInSubProcess, function()
        local data, ferr = cc:fetchRaw(book, book.coverUrl)
        if data then
            cc:writeRawFile(book, data, max_w, max_h)
        else
            cc:writeRawError(book, ferr, max_w, max_h)   -- 让主线程知道失败原因
        end
    end, false)
    Perf.finish("cover_fork")
    if not (ok_fork and type(pid) == "number") then
        self._cover_inflight[key] = nil
        if callback then callback(nil) end
        return
    end

    local function poll()
        if not ffiutil.isSubProcessDone(pid, false) then
            UIManager:scheduleIn(0.1, poll)
            return
        end
        self._cover_inflight[key] = nil
        Perf.begin("cover_store")
        local ok2, p, perr = pcall(function()
            return cc:storeFromRawFile(book, max_w, max_h)
        end)
        Perf.finish("cover_store", tostring(book and book.name or ""))
        if not (ok2 and p) then cc:markFailed(book, max_w, max_h, perr) end
        if callback then callback(ok2 and p or nil) end
    end
    UIManager:scheduleIn(0.1, poll)
end
-- 未缓存封面不阻塞书架：先显示占位，再逐张静默下载并局部刷新。
-- 用 generation 号防止翻页/关闭后旧队列继续刷新界面。
function XRead:_queueMissingCovers(books, first, last, layout, miui_books, view, refresh_fn, on_done)
    local finished = false

    local function finish()
        if finished then return end
        finished = true
        if on_done then pcall(on_done) end
    end
    if os.getenv("XREAD_COVER_ASYNC") == "0" then finish() return end
    local queue = {}
    for i = first, last do
        local book = books[i]
        if book and not self.cover_cache:pathFor(book, layout.cover_w, layout.cover_h)
            and self.cover_cache:sourceFor(book) then
            queue[#queue + 1] = { i = i, book = book }
        end
    end
    if #queue == 0 then finish() return end
    local gen = (self._cover_generation or 0) + 1
    self._cover_generation = gen

    local function nextOne(k)
        Perf.phase("cover_queue_" .. tostring(k))
        if k > #queue then finish() return end
        UIManager:scheduleIn(0.05, function()
            if self._cover_generation ~= gen or view._miu_closed then finish() return end
            -- 后端不可达时整队放弃，别一张一张撞超时（每张都是同步请求，会冻 UI）
            if not self:_backendUsable() then finish() return end
            -- 弹层开着时封面下载让路，别让同步 HTTP 卡住弹层里的点击
            if self:_uiHasOverlay() then
                UIManager:scheduleIn(1.5, function() nextOne(k) end)
                return
            end
            local item = queue[k]
            -- 网络段进子进程，主线程只做解码 + 局部刷新，不再被单张 8s 冻住
            self:_fetchCoverAsync(item.book, layout.cover_w, layout.cover_h, function(p)
                if self._cover_generation ~= gen or view._miu_closed then finish() return end
                if p and miui_books[item.i] then
                    miui_books[item.i].cover_path = p
                    if SHARED.cover_paths then SHARED.cover_paths[item.book] = p end
                    if refresh_fn then
                        refresh_fn(item.i)
                    elseif view.updateItems then
                        view:updateItems()
                    end
                end
                nextOne(k + 1)
            end)
        end)
    end
    nextOne(1)
end
-- 无封面书籍定时静默拉取：书架/首页显示期间，后台每 cover_retry_ttl 秒
-- 刷新一次书架元数据（后端可能稍后才生成封面），把新出现的封面逐张
-- 下载到本地缓存；首页视图下载成功即动态刷新对应卡片。
function XRead:_startCoverRetryLoop(view, on_cover)
    if os.getenv("XREAD_COVER_ASYNC") == "0" then return end
    if not self.client then return end
    self:_stopCoverRetryLoop()
    -- 后台封面补救的节奏（这是全插件最「主动」的一个后台任务，必须收敛）：
    --   · 起始 120s 一轮；本轮一张封面都没补到时指数退避，最长 15 分钟；
    --   · 只有「本地内存里没有书架」或每 10 轮才真去拉一次 getBookshelf
    --     （原来每一轮都拉，5 分钟一次全量书架 + 每 12 轮一次 refresh，
    --      后端和 500MB 设备都吃不消）；
    --   · 封面都齐了、书架也没变化 → 这一轮完全不发请求。
    local ttl_min = tonumber(self:getSetting("cover_retry_ttl", "120")) or 120
    if ttl_min < 60 then ttl_min = 60 end
    local ttl_max = math.max(ttl_min * 4, 900)
    local ttl = ttl_min
    local generation = (self._cover_retry_generation or 0) + 1
    self._cover_retry_generation = generation
    local rounds = 0

    local function round()
        if generation ~= self._cover_retry_generation then return end
        if not view or view._miu_closed or view._closed then return end
        -- 后端不可达：整轮跳过（这一轮里全是同步请求，会让首页每轮冻结十几秒）
        if not self:_backendUsable() then
            UIManager:scheduleIn(ttl, round)
            return
        end
        -- 弹层开着时整轮让路，1.5s 后重试
        if self:_uiHasOverlay() then
            UIManager:scheduleIn(1.5, round)
            return
        end
        rounds = rounds + 1
        -- 1) 书架元数据：首轮 / 每 10 轮 / 内存里没有时才拉
        local books = self._shelf_books
        local fetched = false
        if rounds == 1 or rounds % 10 == 0 or type(books) ~= "table" or #books == 0 then
            local ok, fresh = pcall(function() books = self.client:getBookshelf() end)
            if ok and type(books) == "table" and #books > 0 then
                fetched = true
                books = BookFilter.filterReadable(books)
                self._shelf_books = books
                pcall(function() self.meta_cache:putShelf(books) end)
            else
                books = self._shelf_books
            end
        end
        if type(books) ~= "table" or #books == 0 then
            UIManager:scheduleIn(ttl, round)
            return
        end
        -- 2) 缺本地封面缓存的书逐张下载（间隔 1s 错峰）
        local layout = GridShelf.computeLayout(#books)
        local queue = {}
        for _, b in ipairs(books) do
            if not self.cover_cache:pathFor(b, layout.cover_w, layout.cover_h)
                and self.cover_cache:sourceFor(b) then
                queue[#queue + 1] = b
            end
        end
        if #queue == 0 then
            -- 都齐了：不再下载，也不每轮拉书架，退避到最长间隔
            if fetched then ttl = ttl_min else ttl = math.min(ttl_max, ttl * 2) end
            UIManager:scheduleIn(ttl, round)
            return
        end

        local function nextOne(k, added)
            if generation ~= self._cover_retry_generation then return end
            if not view or view._miu_closed or view._closed then return end
            if k > #queue then
                if added > 0 then logger.info("xread cover retry: fetched", added) end
                -- 补到过东西：回到最快节奏；一张都没补到（多半是书源挂了）：退避
                if added > 0 then ttl = ttl_min else ttl = math.min(ttl_max, ttl * 2) end
                UIManager:scheduleIn(ttl, round)
                return
            end
            local b = queue[k]
            UIManager:scheduleIn(1.0, function()
                if generation ~= self._cover_retry_generation then return end
                if self:_uiHasOverlay() then
                    UIManager:scheduleIn(1.5, function() nextOne(k, added) end)
                    return
                end
                -- 网络段进子进程，主线程只做解码 + 回调
                self:_fetchCoverAsync(b, layout.cover_w, layout.cover_h, function(p)
                    if p and on_cover then pcall(on_cover, b) end
                    nextOne(k + 1, added + ((p ~= nil) and 1 or 0))
                end)
            end)
        end
        nextOne(1, 0)
    end
    UIManager:scheduleIn(ttl, round)
end

function XRead:_stopCoverRetryLoop()
    self._cover_retry_generation = (self._cover_retry_generation or 0) + 1
end
function XRead:showShelfGrid(books, page, cover_paths)
    -- 记下来：阅读器里的目录页直接复用书架已缓存的封面
    SHARED.cover_paths = cover_paths
    if self._shelf_view then
        UIManager:close(self._shelf_view)
        self._shelf_view = nil
    end
    local view = GridShelf:new{
        books = books,
        title = _("我的书架"),
        cover_paths = cover_paths,
        page = page,
        -- 点封面 = 直接开书（相当于 XRead-kindle 的“点开即读”）
        on_select = function(book)
            self:openBook(book)
        end,
        -- 长按封面 = 看目录/换章
        on_hold = function(book)
            self:showBookCatalog(book, cover_paths[book])
        end,
        on_page_changed = function(new_page)
            local paths = {}
            local layout = GridShelf.computeLayout(#books)
            local first = (new_page - 1) * layout.page_size + 1
            local last = math.min(#books, first + layout.page_size - 1)
            Trapper:wrap(function()
                paths = self:prepareCovers(books, first, last, layout)
            end)
            self:showShelfGrid(books, new_page, paths)
        end,
    }
    self._shelf_view = view
    SHARED.shelf_view = view
    UIManager:show(view)
    Perf.phase("shelf_shown")
end

-- ---------- 第一步：miuread 书架视觉层（数据仍走 xread.client） ----------
-- 把 xread 书本契约转成 miui FullShelfView.books 契约
function XRead:_toMiuiBooks(books, cover_paths)
    local out = {}
    for i, book in ipairs(books) do
        local total = tonumber(book.totalChapterNum) or 0
        local dur = tonumber(book.durChapterIndex) or 0
        local progress = 0
        if total > 0 and dur > 0 then
            progress = math.floor(dur / total * 100 + .5)
            if progress > 100 then progress = 100 end
        end
        out[i] = {
            title = book.name or _("未命名"),
            author = book.author or "",
            cover_path = cover_paths[book],
            progress = progress,
            bookId = tostring(book.bookUrl or ""),
            _xread_book = book,
        }
    end
    return out
end
-- 把「最近在读」的书组装成首页 hero 数据。
-- 封面右侧信息按微信读书样式分行：作者·来源 / 阅读进度·上次时间 / 分类·章数 / 简介
-- 供 showHome 与「刷新最近阅读」局部刷新共用，避免两处格式漂移。
function XRead:_makeHeroInfo(hero_book, cover_paths)
    local hero = self:_toMiuiBooks({ hero_book }, cover_paths)[1]
    hero.subtitle = _("继续阅读")
    local total = tonumber(hero_book.totalChapterNum) or 0
    local dur = tonumber(hero_book.durChapterIndex) or 0
    local read_time = tonumber(hero_book.durChapterTime) or 0
    -- 章节规模与「上次读到」合并成一行：原来 source_line 是「阅读X · 共 N 章」，
    -- last_read_text 又是「上次读到第 X 章 · 共 N 章」，「共 N 章」出现两遍。
    -- 现在信息行只有三行（作者/阅读至/章节），一眼看完不重复。
    hero.last_read_text = ""
    -- 简介只来自后端书架数据（书源抓取时带回来的字段），前端不生成内容。
    -- 不同书源/后端版本用的字段名不一样，这里按常见别名依次取；
    -- 有的书写简介、有的书（如家父汉高祖）后端本身就是空串，前端只能显示「暂无简介」。
    local intro_text = ""
    local intro_dropped = 0
    for _, key in ipairs({ "intro", "description", "desc", "summary",
            "bookIntro", "introduction", "brief", "introText" }) do
        local v = tostring(hero_book[key] or "")
        if v ~= "" then
            -- 后端简介常带 HTML 标签、残缺实体，以及书源把章节列表/作者来源
            -- 塞进简介的噪声。intro_text 保留段落并过滤非简介内容。
            local clean, dropped = MiuiUtil.intro_text(v)
            intro_dropped = intro_dropped + (dropped or 0)
            if clean ~= "" then intro_text = clean break end
        end
    end
    if Autotest.enabled() then
        Autotest.logf("hero_intro_filtered dropped=%d empty=%s",
            intro_dropped, tostring(intro_text == ""))
    end
    hero.description = intro_text
    -- 参考图的排法：作者、来源各占一行（来源换行，不和作者挤同一行），
    -- 然后是「最新 · 最新章节名」，再是进度，最后是章节规模。
    local author = tostring(hero_book.author or ""):gsub("^%s+", ""):gsub("%s+$", "")
    local origin = tostring(hero_book.originName or ""):gsub("^%s+", ""):gsub("%s+$", "")
    -- 作者行带前缀「作者 · 」：和下面「最新 · 」「阅读至 」保持同一种写法，
    -- 否则一行光溜溜的人名读者还得自己猜是作者还是书源。
    hero.author_line = author ~= "" and (_("作者 · ") .. author) or ""
    hero.origin_line = origin
    local meta_bits = {}
    if author ~= "" then meta_bits[#meta_bits + 1] = author end
    if origin ~= "" then meta_bits[#meta_bits + 1] = origin end
    hero.meta_line = table.concat(meta_bits, " · ")
    -- 「最新 · 最新章节名」：后端书架接口直接带 latestChapterTitle（如「第453话」），
    -- 不需要为首页再拉一次目录。个别老后端没有这个字段时退回目录缓存的最后一章。
    local latest_title = tostring(hero_book.latestChapterTitle or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if latest_title == "" then
        pcall(function()
            local chapters = self.meta_cache and self.meta_cache:getChapters(hero_book) or nil
            if type(chapters) ~= "table" then return end
            for i = #chapters, 1, -1 do
                local c = chapters[i]
                if type(c) == "table" and c.isVolume ~= true then
                    local t = tostring(c.title or ""):gsub("^%s+", ""):gsub("%s+$", "")
                    if t ~= "" then latest_title = t break end
                end
            end
        end)
    end
    -- 0.6.101：章节号统一阿拉伯数字。后端 latestChapterTitle 可能是
    --「第一百二十一章」这类中文数字，比阿拉伯数字宽一倍会挤占详情行。
    latest_title = MiuiUtil.arabicChapterNo(latest_title)
    hero.latest_line = latest_title ~= "" and (_("最新 · ") .. latest_title) or ""
    -- 阅读进度行（用户指定）：从「阅读至 N% · 今天 22:37」改成
    -- 「已读 · 第 107 章 · 今天 22:37」——章节号比百分比更有信息量，
    -- 百分比仍由卡片底部进度条表达。
    -- 0.6.101：「最近」改为「已读」，与「已读 N/M 章」口径一致。
    if read_time > 0 then
        local hour = os.date("%H:%M", read_time)
        local today = os.date("%Y%m%d")
        hero.when_text = os.date("%Y%m%d", read_time) == today
            and _("今天 ") .. hour or os.date("%m月%d日 ", read_time) .. hour
        local bits = { _("已读") }
        if dur > 0 then bits[#bits + 1] = T(_("第 %1 章"), tostring(dur + 1)) end
        bits[#bits + 1] = hero.when_text
        hero.progress_line = table.concat(bits, " · ")
    else
        hero.progress_line = _("阅读至 ") .. tostring(hero.progress or 0) .. "%"
    end
    -- 末行只保留「共 N 章」：章节号已经并到上一行，再写「上次读到第 X 章」就重复了。
    hero.last_chap_line = total > 0 and T(_("共 %1 章"), tostring(total)) or ""
    -- 经典（无仪表盘）布局仍按原来的字段读，保持向后兼容
    hero.source_line = hero.last_chap_line
    hero.last_read_text = ""
    hero.on_tap = function() self:openBook(hero_book) end
    -- 右上角改为「刷新最近阅读」按钮
    hero.on_refresh = function() self:refreshRecentBook() end
    return hero
end

function XRead:showMiuiShelfGrid(books, page, cover_paths)
    SHARED.cover_paths = cover_paths
    if self._shelf_view then
        UIManager:close(self._shelf_view)
        self._shelf_view = nil
    end
    local miui_books = self:_toMiuiBooks(books, cover_paths)
    local view
    view = MiuiShelf.show{
        books = miui_books,
        title = _("我的书架"),
        -- 标题「共 N 本」由 shelf_grid 用同款 toc-kit 样式渲染（与首页一致）
        page = page,
        on_select = function(mbook)
            self:openBook(mbook._xread_book)
        end,
        on_hold = function(mbook)
            -- 长按封面 = 移除书籍；目录页由短按进书后从正文菜单打开
            self:removeBookFlow(mbook._xread_book)
        end,
        on_page_changed = function(new_page, first, last, shelf_view)
            -- miui 内部已按新页重建；这里补下新页封面再刷新
            local layout = GridShelf.computeLayout(#books)
            local paths = self:prepareCovers(books, first, last, layout, true)
            for i = first, last do
                if miui_books[i] then
                    miui_books[i].cover_path = paths[books[i]]
                end
            end
            SHARED.cover_paths = paths
            if shelf_view then
                shelf_view:updateItems()
                self:_queueMissingCovers(books, first, last, layout, miui_books, shelf_view)
            end
        end,
        on_back = function()
            -- 书架第一页点返回：回「我的首页」
            local shelf = self._shelf_view
            self._shelf_view = nil
            SHARED.shelf_view = nil
            local home = self._home_view
            if home and not home._miu_closed then
                -- 首页还在栈里：关书架后直接唤醒它，瞬间回首页。
                -- 不做 setDirty("all","full")：那会把栈底的文件管理器一起
                -- 标脏并触发整屏刷新，真机上就是「闪一下 KOReader 页面」。
                if shelf and not shelf._miu_closed then
                    pcall(function() UIManager:close(shelf) end)
                end
                pcall(function() self:_startHomeTicker(home) end)
                UIManager:setDirty(home, "ui")
                -- 略后再按最新进度重建一次（静默，读者可能已经翻过章）
                UIManager:scheduleIn(1.2, function()
                    if self._opening_book or SHARED.open_path then return end
                    if self._home_view ~= home or home._miu_closed then return end
                    pcall(function() self:_refreshHomeIfOpen() end)
                end)
            else
                -- 首页已不在栈里：先建好新首页（新页压在书架之上），
                -- 再收掉书架；中间不留 repaint 空档。
                local ok, err = pcall(function() self:showHome(self._home_shelf_page or 1) end)
                if not ok then
                    logger.warn("xread back to home failed:", tostring(err))
                    local body, hint = readable_error_parts(err)
                    self:showInfo{ title = _("返回首页失败"), msg = body, note = hint }
                elseif shelf and not shelf._miu_closed then
                    pcall(function() UIManager:close(shelf) end)
                end
            end
        end,
        on_close = function()
            self._shelf_view = nil
            -- 书架以任何方式关掉（返回键/开书/系统关闭）后，首页心跳要接回来；
            -- 开书中（_opening_book）由 openBook 自己管，别在这里抢
            if self._opening_book or SHARED.open_path then return end
            local home = self._home_view
            if home and not home._miu_closed then self:_startHomeTicker(home) end
        end,
    }
    self._shelf_view = view
    SHARED.shelf_view = view
    -- 首屏未缓存的封面走后台补，不阻塞书架显示
    local layout = GridShelf.computeLayout(#books)
    local first = (page - 1) * layout.page_size + 1
    local last = math.min(#books, first + layout.page_size - 1)
    self:_queueMissingCovers(books, first, last, layout, miui_books, view)
    -- 无封面书籍定时静默拉取（书架打开期间；封面写缓存，翻页/下次进书架生效）
    self:_startCoverRetryLoop(view, nil)
end

-- ---------- 书架长按进来的目录页（选中就直接开书） ----------

function XRead:showBookCatalog(book, cover_path, page)
    if not cover_path then
        local layout = GridShelf.computeLayout(1)
        cover_path = self.cover_cache:pathFor(book, layout.cover_w, layout.cover_h)
        -- 不在打开目录前同步下载封面：没有本地缓存的书要先卡 8~16s 才出目录。
        -- 先渲染占位块，目录出来后再在空闲时补一张（下次打开就直接命中）。
        if not cover_path and self.cover_cache:sourceFor(book) then
            UIManager:scheduleIn(1.5, function()
                if self._opening_book or SHARED.open_path then return end
                if self:_uiHasOverlay() then return end
                -- 网络段进子进程，主线程只做解码
                self:_fetchCoverAsync(book, layout.cover_w, layout.cover_h, nil)
            end)
        end
    end
    self:runQuiet(function()
        local ttl = tonumber(self:getSetting("chapter_cache_ttl", "1800")) or 1800
        local chapters = self.meta_cache:getChapters(book, ttl)
        if not chapters then
            chapters = self.client:getChapterList(book)
            if chapters and #chapters > 0 then self.meta_cache:putChapters(book, chapters) end
        end
        if not chapters or #chapters == 0 then self:showInfo(_("目录为空")); return end
        local dur_idx = tonumber(book.durChapterIndex) or 0
        -- 自动跳到当前章节所在目录页，不用从头翻
        local target_page = page
        if not target_page then
            local L = CatalogView.computeLayout()
            target_page = math.max(1, math.ceil((dur_idx + 1) / math.max(1, L.page_size)))
        end
        self:showCatalog(book, chapters, dur_idx, target_page, cover_path)
    end)
end
-- ---------- 阅读器内：目录 / 跳章 ----------

function XRead:showReaderCatalog(page, order)
    -- 跳章切文档期间：目录只是等新文档就绪的遮罩，缓存轮询/翻页回调会重建它。
    -- onCloseDocument 此时把 SHARED.txt_path 清成 nil，下面的守卫会误判成
    -- 「从别处打开的普通文件」，闪一下「请从书架打开书籍」。切换期间静默跳过。
    if self._switch_overlay then return end
    local doc = self.ui.document
    if not doc or not doc.file then return end
    local book, chapters = SHARED.book, SHARED.chapters
    -- 从别处打开的普通文件：退回书架去选书
    if not book or not chapters or SHARED.txt_path ~= doc.file then
        self:showInfo(_("请从书架打开书籍"))
        return
    end
    if self._catalog_view then
        UIManager:close(self._catalog_view)
        self._catalog_view = nil
    end
    -- 0.6.137：同上——目录的「在读」高亮取自 SHARED.index，
    -- 翻页后立刻点目录时防抖还没跑，会把「在读」标在上一章。先同步重算一次。
    pcall(function()
        if self._refreshReaderChromeFromPage then self:_refreshReaderChromeFromPage() end
    end)
    -- 默认翻到当前章所在的那一页，不用从头翻
    if not page then
        local L = CatalogView.computeLayout()
        local idx = math.max(1, math.min(SHARED.index or 1, #chapters))
        page = math.max(1, math.ceil(idx / math.max(1, L.page_size)))
    end
    local layout = GridShelf.computeLayout(1)
    -- 优先复用书架已经下好的封面（书架缓存按尺寸分 key，这里把可能的书架版式都试一遍）
    local cover_path = SHARED.cover_paths and SHARED.cover_paths[book]
    if not cover_path then
        cover_path = self.cover_cache:pathFor(book, layout.cover_w, layout.cover_h)
    end
    if not cover_path then
        for n = 1, 12 do
            local l = GridShelf.computeLayout(n)
            local p = self.cover_cache:pathFor(book, l.cover_w, l.cover_h)
            if p then cover_path = p; break end
        end
    end
    local view
    view = CatalogView:new{
        book = book,
        chapters = chapters,
        cover_path = cover_path,
        dur_index = (SHARED.index or 1) - 1,
        page = page,
        order = order or "asc",
        back_label = _("返回"),
        on_select = function(i)
            self:jumpToChapterFromCatalog(view, book, chapters, i)
        end,
        on_back = function()
            -- 0.6.131：整屏覆盖层关闭必须显式要求整屏 full 刷。
            -- 原来只 close() + Repaint.after()（0.12s 后补刷）：
            --   · close() 内部走的是 _refresh(nil) —— 空操作，一个刷新都不排队；
            --   · 主循环随后的 _repaint 发现队列是空的，兜底发一次「整屏 partial」
            --     （模拟器实测：close 后 0.6~1.0s 出现 mode=partial 全屏，
            --     再过 0.25~0.3s 才由 Repaint.after() 补一次 full）。
            --   e-ink 上那个整屏 partial 就是半透明的过渡帧：目录（尤其「返回 / 倒序」
            --   这种细线条按钮）还没退干净，底下正文已经从缝里透出来 —— 用户报的现象。
            -- 0.6.132：统一走 Repaint.close(view)，把 full 作为 refreshtype
            -- 直接传给 close；不再用 commit()+forceRePaint()（后者会强制立刻重绘一次，
            -- 与后续 show 叠加时可能多一次刷新）。
            self._catalog_view = nil
            -- 用户没等跳章完成就返回：撤销「等新文档就绪再关目录」的挂起状态
            if self._switch_overlay == view then self._switch_overlay = nil end
            Repaint.close(view)
        end,
        on_order_toggle = function(next_order)
            -- 切顺序时回到第 1 页：倒序就从最后一章开始看
            self:showReaderCatalog(1, next_order)
        end,
        on_page_changed = function(new_page)
            self:showReaderCatalog(new_page, order)
        end,
        cache_fn = function(i) return self:chapterCacheState(book, i) end,
        on_cache_changed = function(p) self:showReaderCatalog(p, order) end,
    }
    self._catalog_view = view
    UIManager:show(view)
    UIManager:setDirty(view, "full")
end
-- 目录页预加载高亮：第 i 章正在后台缓存时返回 "active"

function XRead:chapterCacheState(book, i)
    local cv = SHARED.cache_visual
    if cv and cv.book_url == book.bookUrl and i == cv.active then return "active" end
    -- 已预加载（本地有正文分片）的章节统一高亮，供目录页区分
    if self.chapter_cache and self.chapter_cache:has(book, i) then return "cached" end
    return nil
end

-- 0.6.116：缓存落盘后调用，让打开的目录页立即重算灰底（严格跟随缓存）。
-- 目录页自己有 1.5s 轮询，但空闲 80 次（约 2 分钟）会停；上一章预缓存 /
-- 后台补章完成后主动戳一下，确保「缓存写入 → 目录样式变化」即时可见。
function XRead:_notifyCatalogCache()
    local view = self._catalog_view
    if not view or view._closed then return end
    pcall(function()
        local sig = (type(view._cacheSignature) == "function")
            and view:_cacheSignature() or nil
        if sig ~= view._cache_sig then
            view._cache_sig = sig
            view._cache_idle = 0
            if not view:_refreshCacheRows() then
                local cb = view.on_cache_changed
                if cb then cb(view.page) end
            end
        end
    end)
end
-- 从目录点章节：目录先留着盖住底层书架，等新文档真正就绪（onReaderReady）再关。
-- 之前是「关目录 + 立即全刷 + switchDocument」，中间空档会把书架画出来，
-- 真机表现为点章节先闪一下书架再进正文。
function XRead:jumpToChapterFromCatalog(view, book, chapters, i)
    -- 0.6.123：目录点哪就开哪，不再偷偷跳过卷标题。
    -- 0.6.116 曾在这里用 resolveReadableIndex 把卷标题（isVolume）跳到下一章，
    -- 根因是当时取空正文会弹窗；0.6.122 已改成「取不到正文用标题占位、绝不弹窗」，
    -- 跳过逻辑失去意义反而违背用户意图——点「第一卷 紫霞宗」却跳到第一章正文。
    -- 现在卷标题本身也是一章：有正文就显示正文，无正文就显示标题占位，绝不改落点。
    if os.getenv("XREAD_DIAG") == "1" then
        print(string.format("[XREAD_DIAG] catalog_tap i=%s total=%s title=%s cur=%s",
            tostring(i), tostring(chapters and #chapters),
            tostring(chapters and chapters[i] and chapters[i].title), tostring(SHARED.index)))
    end
    self:dlogd("catalog_tap", "i=%s total=%s title=%s cur=%s",
        tostring(i), tostring(chapters and #chapters),
        tostring(chapters and chapters[i] and chapters[i].title), tostring(SHARED.index))
    -- 0.6.138：点「已经在当前文档里」的章节不再重载文档，直接定位到该章起始页。
    -- 真机反馈：在当前章第一页打开目录、双击当前章，屏幕会黑一下并重新加载一遍
    -- （漫画更明显：要重新解析整个 CBZ）。同一份文档里跳章本来只是 GotoPage 的事。
    do
        local ui = self.ui
        local df = tonumber(SHARED.doc_first)
        local dl = tonumber(SHARED.doc_last)
        local same_doc = ui and ui.document and ui.document.file
            and SHARED.txt_path == ui.document.file
        -- 同章也算：用户双击的正是当前章时，重新解析一遍文档纯属白等
        -- （漫画要重新打开整个 CBZ），定位到章首即可。
        if same_doc and df and dl and i >= df and i <= dl then
            local page
            local cl = SHARED.comic_layout
            if type(cl) == "table" and #cl > 0 then
                page = select(1, ComicLayout.rangeOf(cl, i))
            else
                local toc = ui.toc and ui.toc.toc
                local entry = type(toc) == "table" and toc[i - df + 1] or nil
                page = entry and tonumber(entry.page)
            end
            if page and page > 0 then
                self:dlogd("catalog_locate", "i=%d page=%d same_doc=1", i, page)
                self._catalog_view = nil
                pcall(function() Repaint.close(view) end)
                UIManager:nextTick(function()
                    pcall(function() ui:handleEvent(Event:new("GotoPage", page)) end)
                    pcall(function() self:_refreshReaderChromeFromPage() end)
                end)
                return
            end
        end
    end
    if self._switch_overlay and self._switch_overlay ~= view then
        -- 0.6.133：这里关的是「另一个插件实例遗留的等待浮层」（FM / ReaderUI 各一份），
        -- 纯关闭且紧接着就要进入换章冻结。裸 close 会被兜底成整屏 partial，
        -- 把底下的旧正文先画出来一帧再冻结 —— 用户看到的就是「闪一下再跳章」。
        pcall(function() Repaint.close(self._switch_overlay) end)
    end
    self._switch_overlay = view
    self._catalog_view = nil
    -- 兜底：新文档一直没就绪（网络失败/文件坏）也不能把目录永久留在屏幕上
    UIManager:scheduleIn(15, function()
        if self._switch_overlay == view then
            self._switch_overlay = nil
            pcall(function() Repaint.close(view) end)   -- 0.6.132：close 自带 full
        end
    end)
    -- 0.6.117：目录点未缓存章节也走子进程预取 + 非阻塞等待，避免同步抓正文卡 UI。
    -- 目录浮层保持盖住底衬，正文就绪后 openAtChapter 切换；失败由浮层兜底计时器收掉。
    self:_openChapterPrefetched(book, chapters, i)
end

function XRead:showCatalog(book, chapters, dur_index, page, cover_path, order)
    Perf.begin("catalog_open")
    if self._catalog_view then
        UIManager:close(self._catalog_view)
        self._catalog_view = nil
    end
    local view
    view = CatalogView:new{
        book = book,
        chapters = chapters,
        cover_path = cover_path,
        dur_index = dur_index,
        page = page or 1,
        order = order or "asc",
        on_select = function(i)
            -- 同阅读器内目录：目录盖到新文档就绪再关，避免中间空档闪出书架/首页
            self:jumpToChapterFromCatalog(view, book, chapters, i)
        end,
        on_back = function()
            -- 0.6.131：同阅读器内目录——先整屏 full 刷干净再建书架。
            -- 原来 forceRePaint() 在队列为空时会被兜底成「整屏 partial」，
            -- 目录的按钮线条会半透明地留在正文上，再被书架盖掉。
            self._catalog_view = nil
            Repaint.close(view)   -- 0.6.132：先整屏 full 刷干净再建书架
            self:showBookshelf(self._shelf_page or 1)
        end,
        on_order_toggle = function(next_order)
            self:showCatalog(book, chapters, dur_index, 1, cover_path, next_order)
        end,
        on_page_changed = function(new_page)
            self:showCatalog(book, chapters, dur_index, new_page, cover_path, order)
        end,
        cache_fn = function(i) return self:chapterCacheState(book, i) end,
        on_cache_changed = function(p)
            self:showCatalog(book, chapters, dur_index, p, cover_path, order)
        end,
    }
    self._catalog_view = view
    UIManager:show(view)
    UIManager:setDirty(view, "full")
    Perf.finish("catalog_open", "chapters=" .. tostring(#(chapters or {})))
end

-- ---------- 开书：1 章即开 ----------
-- 开书没走成（未登录 / 目录为空）时的收尾：解除开书标记，
-- 并把 openBook 开头为「让路」而停掉的首页定时任务放回去，
-- 否则首页时钟与连接状态会一直停在点书那一刻，封面也不再重试。
function XRead:_cancelOpenBook()
    self._opening_book = false
    local home = self._home_view
    if home and not home._miu_closed then
        self:_startHomeTicker(home)
        self:_startCoverRetryLoop(home, function(b)
            pcall(function() home:updateBook(tostring(b.bookUrl)) end)
        end)
    end
end

function XRead:openBook(book)
    Perf.begin("open_book")
    -- 开书优先：先把「抢网络/抢 UI 线程」的后台任务全部停掉，再走网络取章节。
    -- 之前从书架点书慢，就是因为书架显示后还有一串目录预取、封面下载和
    -- health 心跳排队（都是同步阻塞请求），和开书互相等。
    self._opening_book = true
    self._prefetch_generation = (self._prefetch_generation or 0) + 1
    self._cover_generation = (self._cover_generation or 0) + 1
    self:_stopHomeTicker()
    self:_stopCoverRetryLoop()
    -- 8s 兜底复位必须带代次：8s 内又点开第二本书时，
    -- 第一本的定时器会把第二本的守卫提前解除，导致后台任务插队抢网络。
    self._open_generation = (self._open_generation or 0) + 1
    local open_gen = self._open_generation
    UIManager:scheduleIn(8, function()
        if self._open_generation ~= open_gen then return end
        self._opening_book = false
    end)
    -- 记住最后一次打开的书：首页「最近阅读」卡片实时指向它（写进设置，重启后仍生效）
    self._last_open_book_url = tostring((book and book.bookUrl) or "")
    self:saveSetting("last_book_url", self._last_open_book_url)
    -- 目录：优先本地缓存。**过期也先用**——点书时为了目录新章节再等后端
    -- 重新抓一遍目录（几秒）是进书慢的主因；目录刷新改由后台静默补。
    local ttl = tonumber(self:getSetting("chapter_cache_ttl", "1800")) or 1800
    local chapters = self.meta_cache:getChapters(book, ttl)
    local using_stale = false
    if not chapters then
        chapters = self.meta_cache:getChapters(book, nil)
        using_stale = chapters ~= nil
    end
    local start = (tonumber(book.durChapterIndex) or 0) + 1
    if start < 1 then start = 1 end
    if chapters and start > #chapters then start = #chapters end
    -- 这一章正文是否已在本地：决定「点了就能开」还是「必须联网取」
    -- 0.6.142：改用带 url 的 get 判定（不再只看文件在不在）——
    -- 序号命中的可能是目录刷新前的旧章，那种「已缓存」会让开书直接开错章。
    local _first_ch = type(chapters) == "table" and chapters[start] or nil
    local cached_first = self.chapter_cache:get(book, start, _first_ch and _first_ch.url) ~= nil
    -- 0.6.138 全流程日志：点书这一刻的起点（目录来源 / 是否已缓存本章 / 起读章）
    self:dlog("open_book", "begin name=%s start=%d chapters=%s cached_first=%s stale_dir=%s",
        tostring(book and book.name), start, tostring(chapters and #chapters or 0),
        tostring(cached_first), tostring(using_stale))
    -- 0.6.116 开书加速：无本地缓存时，fork 子进程并行抓当前章正文（与探活同跑），
    -- 等 openAtChapter 时缓存多半已命中，省掉同步 15s 等待。失败静默走原兜底。
    if not cached_first and chapters and not isComicBook(book) then
        self:_prefetchCurrentContent(book, chapters, start)
    end

    local function proceed()
        self:runQuiet(function()
            if not self:ensureLogin() then
                self:_cancelOpenBook()
                return
            end
            -- 进入同步：开书前主动拉一次云端进度，跟随其它设备读到的最新章。
            -- 失败/未开启时保持本地缓存位置，不影响开书。
            if self:syncOnOpenEnabled() then
                local cloud = self:fetchCloudChapterIndex(book)
                -- 0.6.138 全流程日志：开书云同步（读到哪一章以云端为准与否）
                self:dlog("sync_open", "cloud=%s local=%d use=%s",
                    tostring(cloud), start, tostring(cloud ~= nil and cloud ~= start))
                if cloud and cloud ~= start then
                    start = cloud
                    book.durChapterIndex = cloud - 1
                    if chapters and start > #chapters then start = #chapters end
                    pcall(function()
                        self.meta_cache:updateShelfProgress(
                            book.bookUrl or book.name, cloud - 1, os.time())
                    end)
                    if Autotest.enabled() then
                        Autotest.log("sync_open chapter=" .. tostring(cloud))
                    end
                end
            end
            local chs = chapters
            if not chs or #chs == 0 then
                chs = self.client:getChapterList(book)
                if chs and #chs > 0 then self.meta_cache:putChapters(book, chs) end
            elseif using_stale then
                -- 用的旧目录：后台补一次新目录（refresh=1 让后端重抓），不挡这次开书
                self:_bgFetchChapters(book, 1, 1)
            end
            if not chs or #chs == 0 then
                self:showInfo(_("目录为空"))
                self:_cancelOpenBook()
                return
            end
            local st = start
            if st < 1 then st = 1 end
            if st > #chs then st = #chs end
            if os.getenv("XREAD_AUTOTEST") == "opentime" then
                Autotest.log("opentime: chapters_ready=" .. autotest_now())
            end
            -- 0.6.117：无缓存的当前章不再在 UI 线程同步抓（12-15s 卡 UI）。
            -- openBook 开头已 fork 预取当前章；这里非阻塞等它落盘后再秒开。
            -- 已有缓存或云同步改写 start 时，内部自动走原路径。
            self:_openChapterPrefetched(book, chs, st)
        end)
    end
    if cached_first and chapters then
        -- 本地齐活：不探活、不等网络，直接开
        if Autotest.enabled() then Autotest.log("openbook_quick") end
        proceed()
        return
    end
    -- 需要联网：先 2.5s 探活。地址不通时立刻提示，不再让点书毫无反应地卡半分钟。
    self:withBackend(proceed, {
        on_fail = function() self:_cancelOpenBook() end,
    })
end
-- 抓“当前这一章”（本地分片有就直接用），拼好 TXT 立刻打开；
-- 剩下的章节交给后台静默缓存。
--- 静默打开本地 HTML：seamless 避开「正在打开文件」提示框；处理旧 ReaderUI 拆除时序。
--- 从 openAtChapter 拆出，逻辑逐字不变（nextTick + doOpen 重试）。
--- 收掉等待中的目录浮层（正文失败/写入失败时用），避免兜底计时器 15s 后再关。
function XRead:_closeSwitchOverlay()
    local overlay = self._switch_overlay
    if overlay then
        self._switch_overlay = nil
        -- 0.6.133：等待浮层是整屏压暗层，裸 close 会被 KOReader 兜底成整屏 partial，
        -- 灰底残留要等下一次 full 才消失。统一走 Repaint.close（close 自带 full）。
        pcall(function() Repaint.close(overlay) end)
    end
end

function XRead:_openHtmlSeamless(path, after_open)
    Perf.begin("reader_open")
    -- 0.6.113：换章「闪首页 / 闪白屏」的正解。
    -- 根因：switchDocument 先 onClose 旧阅读器、异步建新阅读器，中间 forceRePaint()
    -- 会把窗口栈里的底衬（我的首页/书架）画出来 → 闪首页。
    -- 纯色全屏 widget 遮挡会在旧阅读器还在时整屏刷成纯色 → 闪白屏，故不可用（0.6.112 教训）。
    -- 正解：用 KOReader 官方 setSuspendRepaints 冻结重绘三函数（setDirty/_refresh/_repaint），
    -- 从发起切换到新阅读器 show 完成之间屏幕保持旧正文；恢复后一次全刷画出新正文，
    -- 中间帧完全不显示。网络/文件/事件照常跑，watchdog 6s 兜底防卡死。
    -- 所有权：只有确实由我们启动的冻结才由我们恢复，避免误解除 KOReader 内部的 suspend。
    local owned_freeze = false
    local freeze_gen = nil
    -- 0.6.116：标记「正在换文档」，让 onCloseDocument 区分跳章与真正退出（退出才清缓存）
    SHARED.doc_switching = true
    -- 0.6.129：换文档窗口门控。
    -- 换章走 switchDocument 会在 ReaderUI:init 里重跑 onReaderReady，此时新正文
    -- 还没有 show/绘制，而页尾文本已经变成新页码。0.6.128 里 onReaderReady 路径上的
    -- footer:updateFooterText(true) 会「只重绘页尾区域并立即局部刷」
    -- （readerfooter.lua 的 force_repaint 分支），于是新页码先落地、正文后落地。
    -- 这里在换文档期间关掉「单独刷页尾」，文本照常更新，交给正文那一帧一起画。
    -- 6.5s 硬兜底：换文档流程异常时不能把门控永久留在开着的状态。
    SHARED.footer_gate = true
    -- 0.6.130：门控必须带代次。连点换章时，上一次的 6.5s 兜底 / 1.15s 解锁定时器
    -- 会在本次开章期间到点，把本次刚置上的 gate 清掉（实测 gate 恒为 nil，门控形同虚设）。
    -- 与 repaint.lua 里 surface_gen 的处理方式一致：只允许「自己那一代」清自己。
    SHARED.footer_gate_gen = (SHARED.footer_gate_gen or 0) + 1
    local gate_gen = SHARED.footer_gate_gen
    UIManager:scheduleIn(6.5, function()
        if SHARED.footer_gate_gen == gate_gen then SHARED.footer_gate = nil end
    end)
    local ReaderUI = require("apps/reader/readerui")
    local function resumeAndThen()
        if owned_freeze then
            owned_freeze = false
            -- 0.6.133：原生 setSuspendRepaints 在多数机型/版本上不存在（v2026.07.1 就没有），
            -- 已换成 Repaint.suspend_render/resume_render 的自带实现。
            local resumed = false
            pcall(function() resumed = Repaint.resume_render(freeze_gen) end)
            pcall(function() UIManager:setDirty(nil, "full") end)
            if not resumed then
                -- 冻结已被更新的一次换章接管：恢复与 settle 都交给它，这里不再补刷，
                -- 否则连点换章会叠出多次整屏全刷（真机就是连闪几下黑屏）。
                SHARED.doc_switching = nil
                if after_open then pcall(after_open) end
                return
            end
            -- 0.6.122 根治「换章残留 + 过一会才显示全」：
            -- reader 刚进窗口栈时 crengine 正文尚未渲染完，恢复瞬间的第一刷只会
            -- 画出半屏正文/底衬残影，随后靠正文自己的局部 dirty 慢慢补上——
            -- 真机表现为「先看到残留，过一段时间才显示全」。
            -- 0.6.133：冻结真正生效后，原来「0.35s / 1.1s 无条件各补一次整屏 full」
            -- 在快设备上是纯浪费（实测三帧 MD5 完全一致，每换章多黑闪两次）。
            -- 改成比对缓冲指纹：画面没变就不刷，慢设备上迟到的重绘仍会被清掉。
            UIManager:nextTick(function()
                local base = Repaint.screen_fingerprint()
                Repaint.full_if_changed("reader.switch.settle1", 0.35, base)
                Repaint.full_if_changed("reader.switch.settle2", 1.1, base)
            end)
        end
        -- 0.6.129：换文档结束后再解锁页尾单独刷新（0.35s/1.1s 两次 settle 全刷之后再放行），
        -- 让「新页码」第一次出现在屏幕上时，一定与正文的整屏刷同一帧。
        UIManager:scheduleIn(1.15, function()
            if SHARED.footer_gate_gen == gate_gen then SHARED.footer_gate = nil end
        end)
        -- 0.6.116：换文档完成，清除 switching 标志（onReaderReady 也会清，双保险）
        SHARED.doc_switching = nil
        if after_open then pcall(after_open) end
    end
    -- 0.6.117 关键修复：换章「残留书架/首页、要再点一下才见正文」。
    -- 根因：after_open 在 ReaderUI:init 里触发（readerui.lua:526），早于 UIManager:show(reader)。
    -- 旧代码固定 0.12s 后恢复重绘；KPW3 等慢设备上 crengine 渲染 + show 可能超过 0.12s，
    -- 恢复瞬间新 reader 还没进窗口栈，setDirty(nil,"full") 画的是栈底衬（书架/首页）→ 残影，
    -- 用户再点一下触发重绘才显示正文。
    -- 正解：冻结期间 reader 仍会正常 show 进栈（只是 setDirty 被 NOP 不重绘），
    -- 轮询窗口栈确认「新 reader 已 show 且是当前文档」后再恢复重绘并全刷，画的一定是正文。
    -- 3s / 60 次兜底（早于 watchdog 6s），避免极慢设备卡死。
    local resume_tries = 0
    local function waitReaderShown()
        local inst = ReaderUI.instance
        local shown = false
        if inst and inst.document and inst.document.file == path then
            local stack = UIManager._window_stack
            if type(stack) == "table" then
                for i = #stack, 1, -1 do
                    if stack[i].widget == inst then shown = true break end
                end
            end
        end
        resume_tries = resume_tries + 1
        if shown or resume_tries > 60 then
            resumeAndThen()
        else
            UIManager:scheduleIn(0.05, waitReaderShown)
        end
    end
    local wrapped_after_open = function()
        -- after_open 触发时新 reader 尚未 show，延后到下一 tick 开始轮询窗口栈
        UIManager:nextTick(waitReaderShown)
    end
    UIManager:nextTick(function()
        local tries = 0
        -- 仅当当前没有其它 suspend 在跑时由我们冻结；重绘恢复交给 resumeAndThen。
        -- 0.6.133：不再依赖 KOReader 的 setSuspendRepaints（多数版本没有，pcall 会静默
        -- 失败导致冻结 + settle 全是死代码）；Repaint.suspend_render 内部自带 watchdog。
        freeze_gen = Repaint.suspend_render(6)
        owned_freeze = (freeze_gen ~= nil)

        local function doOpen()
            tries = tries + 1
            if self.ui and self.ui.document then
                self._opening_book = false
                -- 同一路径重复打开时 KOReader/crengine 可能认为"文件没变"而不真正重载，
                -- 表现就是点同一本书同一章「没反应」。touch 一下 mtime 强制失效。
                if self.ui.document.file == path then
                    local tf = io.open(path, "a")
                    if tf then tf:close() end
                end
                -- wrapped_after_open 在 ReaderReady 后恢复重绘 + 执行真正的落点回调
                self.ui:switchDocument(path, true, wrapped_after_open)
                Perf.finish("reader_open", "switch")
                if os.getenv("XREAD_AUTOTEST") == "opentime" then
                    Autotest.log("opentime: reader_shown="
                        .. autotest_now())
                end
                return
            end
            -- 刚从阅读返回时旧 ReaderUI 可能还在拆除中，立即 showReader 会静默失败
            -- （表现为返回后点同一本书没反应、过一会儿才行）：等拆完再开，最多等 2s
            if ReaderUI.instance ~= nil and tries < 20 then
                UIManager:scheduleIn(0.1, doOpen)
                return
            end
            self._opening_book = false
            -- showReader 的 after_open_callback 是第 5 参（readerui.lua:616）。
            pcall(function() ReaderUI:showReader(path, nil, true, nil, wrapped_after_open) end)
            Perf.finish("reader_open", "show")
            if os.getenv("XREAD_AUTOTEST") == "opentime" then
                Autotest.log("opentime: reader_shown="
                    .. autotest_now())
            end
        end
        doOpen()
    end)
end

-- ---------- 正文字号：默认 20，且对全书每一章生效（0.6.139） ----------
-- 背景：插件把书按「每批一章/几章」拼成独立 html，KOReader 的 cre 字号是**按文档**
-- 存在各自 sidecar（cre_font_size）里的。于是在正文设置里把 22 改成 20 只对当前这一章
-- 生效；往前翻回之前打开过的章节时，那个 html 的 sidecar 还是 22，字体就"变回去"了
-- —— 真机反馈的「字体调整没有全部生效」。
-- 做法：字号这个值由插件自己持有（font_size 设置项），每次新文档就绪时对齐一次。
-- 只对阅读X打开的书生效，不影响用户用 KOReader 直接看本地书的字号。
local FONT_SIZE_DEFAULT = 20
function XRead:fontSizePref()
    local v = tonumber(self:getSetting("font_size", tostring(FONT_SIZE_DEFAULT)))
    if not v then v = FONT_SIZE_DEFAULT end
    if v < 12 then v = 12 end
    if v > 255 then v = 255 end
    return v
end
--- 记住用户刚选的字号（正文设置「字号」/ 快捷面板 ± 都走这里）
function XRead:rememberFontSize(size)
    local v = tonumber(size)
    if not v then return end
    if v < 12 then v = 12 end
    if v > 255 then v = 255 end
    if math.abs(v - self:fontSizePref()) < 0.01 then return end
    self:saveSetting("font_size", tostring(v))
    self:dlog("font_pref", "set size=%s", tostring(v))
end
--- 把插件记住的字号应用到当前文档（不等价于 KOReader 原生菜单里的改字号）
function XRead:applyFontSizePref()
    local ui = self.ui
    if not (ui and ui.document and ui.font) then return false end
    local want = self:fontSizePref()
    local cur = nil
    pcall(function() cur = tonumber(ui.font.configurable and ui.font.configurable.font_size) end)
    if cur and math.abs(cur - want) < 0.01 then return false end
    local ok = pcall(function()
        if ui.font.configurable then ui.font.configurable.font_size = want end
        ui.document:setFontSize(Screen:scaleBySize(want))
        -- 顺手写进本文件的 sidecar：下次打开这个 html 时 KOReader 读到的就是新号数，
        -- 不会出现「先按旧号排版、再被我们纠正」的一次多余重排。
        pcall(function()
            if ui.doc_settings then
                ui.doc_settings:saveSetting("cre_font_size", want)
            end
        end)
        local Event = require("ui/event")
        ui:handleEvent(Event:new("UpdatePos"))
    end)
    self:dlog("font_pref", "apply want=%s cur=%s ok=%s", tostring(want),
        tostring(cur), tostring(ok))
    return ok
end

function XRead:openAtChapter(book, chapters, index, after_open, land)
    Perf.begin("open_at_chapter")
    Perf.mark("at_begin")
    Perf.finish("open_book")
    -- 0.6.151（D20）：用户已经点进来了，在途的目录预取（最多 2 条、最长 30s）
    -- 继续跑只会和开书抢同一路网络；这里 terminate + waitpid 收掉。
    pcall(function() self:_cancelBgDirPrefetch("open_book") end)
    -- 0.6.151（D19）：旧命名（书名+32位hash）的 .html/.cbz/_.comic 迁到新主干，
    -- 免得改名/升级后缓存全成孤儿，用户看着「缓存过却又要重下」。
    if type(book) == "table" then pcall(migrateLegacyBookFiles, book) end
    -- 0.6.138：换了书就必须清掉「上一本是不是漫画」的运行时标记。
    -- SHARED.comic_layout 是全局单例，小说读完接着开小说时若不清，
    -- pageChapterIndex 会拿漫画的页表去算小说的章节号（直接算错章）。
    local same_book = SHARED.book and book and
        tostring(SHARED.book.bookUrl or SHARED.book.name) == tostring(book.bookUrl or book.name)
    if not same_book then
        SHARED.is_comic, SHARED.comic_layout = nil, nil
    end
    -- 0.6.123：openAtChapter 不再改 index。目录/进度传入哪一章就打开哪一章。
    -- 0.6.116 的 resolveReadableIndex 跳过是为避开取空弹窗，0.6.122 已用
    -- 「标题占位不弹窗」根治，跳过反而让卷标题跳到别的章。翻页桥/续章的跳过
    -- 仍在各自的调用方（feature_quick_actions）保留，不影响章内/跨章翻页。
    if os.getenv("XREAD_DIAG") == "1" then
        local dch = type(chapters) == "table" and chapters[index] or nil
        print(string.format("[XREAD_DIAG] open_at index=%s total=%s title=%s has_url=%s cached=%s shared_path=%s",
            tostring(index), tostring(chapters and #chapters),
            tostring(dch and (dch.title or dch.name)),
            tostring(dch and ((type(dch.url) == "string" and dch.url ~= "")
                or (type(dch.chapterUrl) == "string" and dch.chapterUrl ~= ""))),
            tostring(type(chapters) == "table" and self.chapter_cache:get(book, index) ~= nil),
            tostring(SHARED.txt_path)))
    end
    local max_chapters = tonumber(self:getSetting("max_chapters", "3")) or 3
    if max_chapters < 1 then max_chapters = 1 end
    local last = math.min(index + max_chapters - 1, #chapters)
    -- 后台本地预加载范围 = 「浏览器缓存预加载章节数」（max_chapters）。
    -- 目录里的缓存高亮也按这个范围变化，与「服务器缓存预加载章节数」解耦：
    -- 服务器缓存只由正文「缓存」按钮按需触发，不再顺带放大本地预加载。
    local bg_last = last
    -- 先取第一章原始 HTML：既能判断漫画，也能复用成正文（不重复请求）
    local raw, raw_ok = nil, false
    -- 0.6.142：缓存分片带章节身份，读的时候把本章 url 一起传进去做校验
    local cur_ch = type(chapters) == "table" and chapters[index] or nil
    local cached_first = self.chapter_cache:get(book, index, cur_ch and cur_ch.url)
    -- 0.6.138 全流程日志：本章正文从哪来（本地分片 / 后端 / 简介兜底 / 标题占位）
    local content_src = (cached_first and cached_first ~= "") and "cache" or nil
    -- 0.6.139：漫画快速通道提到「正文缓存 / 简介兜底」之前。
    -- 原来这里躲在 `if not cached_first` 里面，只要章节缓存里有一段文本（哪怕就是
    -- "[图 1]…" 的占位）就永远进不来 —— 漫画被当小说渲染，且有缓存就再也不自愈。
    -- 现在先问「这本书是不是漫画」：本地已有本话的包、或运行期/落盘的漫画标记，
    -- 都直接走漫画通道；文本缓存对漫画毫无意义，不必也不该参与判断。
    do
        local cbz_local = BOOK_DIR .. "/" .. bookCacheStem(book) .. "_" .. tostring(index) .. ".cbz"
        local has_cbz = lfs.attributes(cbz_local, "mode") == "file"
        if has_cbz or isComicBook(book) then
            self:dlog("comic_open", "fast_path index=%d reason=%s bytes=%d", index,
                has_cbz and "local_cbz" or "known_comic", fileSize(cbz_local))
            return self:downloadComicAndOpen(book, chapters, index, after_open)
        end
    end
    -- 0.6.118 关键修复：序章/简介/作品相关这类「无正文聚合节点」在网络请求之前
    -- 就用 book 简介兜底，彻底避免目录点序章时 getBookContentRaw 取空 → 弹「没有获取到正文」。
    -- 0.6.117 的兜底在联网之后，若另一条路径（预取完成回调）先一步渲染了正文，
    -- 第二次同步调用仍会弹窗（真机表现为「正文已显示却又弹窗」）。
    -- 判断口径：无 url 或标题为序章类；有 url 的正常第一章仍走网络，不受影响。
    local pre_intro_done = false
    if (not cached_first or cached_first == "") and type(chapters) == "table" and chapters[index] then
        local pch = chapters[index]
        local ptitle = tostring(pch.title or "")
        local phas_url = (type(pch.url) == "string" and pch.url ~= "")
            or (type(pch.chapterUrl) == "string" and pch.chapterUrl ~= "")
        local pre_intro_node = (not phas_url) or ptitle:find("序章", 1, true)
            or ptitle:find("楔子", 1, true) or ptitle:find("简介", 1, true)
            or ptitle:find("作品相关", 1, true)
        if pre_intro_node then
            local pintro = ""
            for _, key in ipairs({ "intro", "description", "desc", "summary",
                    "bookIntro", "introduction", "brief", "introText" }) do
                local s = tostring(book[key] or "")
                if s ~= "" then
                    local clean = MiuiUtil.intro_text(s)
                    if clean ~= "" then pintro = clean break end
                end
            end
            if pintro ~= "" then
                cached_first = pintro
                self.chapter_cache:put(book, index, pintro, cur_ch and cur_ch.url)
                pre_intro_done = true
                content_src = "intro"
                if Autotest.enabled() then
                    Autotest.logf("pre_intro fallback index=%s len=%d", tostring(index), #pintro)
                end
            end
        end
    end
    if not cached_first and not pre_intro_done then
        -- 0.6.139：走事件里还没判过漫画，才需要联网数图片。
        -- （本地已有本话包 / 已知漫画这两条已经在上面短路，不再重复判断。）
        local ok, html = pcall(function() return self.client:getBookContentRaw(chapters[index], book) end)
        if ok and type(html) == "string" then
            raw, raw_ok = html, true
            content_src = "network"
            -- 漫画判定：只数图片 URL，不再用「去标签后的正文长度 < 200」。
            -- 旧写法把 <script>/<style> 的内容也算进正文，漫画页的 JS 动辄几千字，
            -- text_len 轻易破 200，导致漫画被当成小说渲染成一串「[图 N]」占位。
            -- 小说正文偶尔也有 1 张插图，所以要 >= 2 张才判漫画，避免误伤。
            local urls = self.client:extractImageUrls(html)
            if looksLikeComic(html, urls) then
                -- 判定为漫画就立刻落盘标记：下次开这本书（含重启后）直接走漫画通道，
                -- 不再依赖「再数一次图片」这种易被缓存挡掉的一次性判断。
                writeComicMark(book, "images=" .. tostring(#urls))
                return self:downloadComicAndOpen(book, chapters, index, after_open)
            end
        end
    end
    if not cached_first and raw_ok then
        cached_first = self.client:toText(raw)
        if cached_first and cached_first ~= "" then
            self.chapter_cache:put(book, index, cached_first, cur_ch and cur_ch.url)
        end
    end
    -- 0.6.117 关键修复：第一章→序章（向前翻）报「没有获取到正文」。
    -- 根因：目录首章常是「序章 / 简介 / 设定」聚合节点（无 url 或正文接口返回空），
    -- 它不夹带在 isVolume 卷节点里，resolveReadableIndex 不会跳过它，
    -- openAtChapter(1) 取正文为空 → 弹窗 → 无法翻到序章页尾。
    -- 而「序章→第一章」走 onEndOfBook 续章拿到的是有 url 的第一章，故一向正常。
    -- 正解：对「无 url 或标题为序章类」的非标准正文章，正文为空时用 book 的简介
    -- （与首页 hero 同一字段集 + intro_text 清洗）兜底，落到序章页尾并写缓存供后续命中。
    -- 只对这些特殊章兜底；有 url 的正常章节取不到正文仍照旧报错，不掩盖真网络故障。
    if (not cached_first or cached_first == "") and type(chapters) == "table" and chapters[index] then
        local ch = chapters[index]
        local title = tostring(ch.title or "")
        local has_url = (type(ch.url) == "string" and ch.url ~= "")
            or (type(ch.chapterUrl) == "string" and ch.chapterUrl ~= "")
        local is_intro_node = (not has_url) or index == 1
            or title:find("序章", 1, true) or title:find("楔子", 1, true)
            or title:find("简介", 1, true) or title:find("作品相关", 1, true)
        if is_intro_node then
            local intro = ""
            for _, key in ipairs({ "intro", "description", "desc", "summary",
                    "bookIntro", "introduction", "brief", "introText" }) do
                local s = tostring(book[key] or "")
                if s ~= "" then
                    local clean = MiuiUtil.intro_text(s)
                    if clean ~= "" then intro = clean break end
                end
            end
            if intro ~= "" then
                cached_first = intro
                -- 只有真实简介才落盘缓存；纯占位不缓存，避免网络抖动时把占位写死
                self.chapter_cache:put(book, index, intro, cur_ch and cur_ch.url)
            elseif title ~= "" then
                -- 简介也为空（后端确实没带）：用章节标题做一屏占位，
                -- 保证「第一章→序章」跨章翻页不弹「没有获取到正文」、能落到序章页尾。
                -- 不写缓存，下次正文可取到时仍会走正常路径。
                cached_first = "　　" .. title .. "\n"
            end
            if Autotest.enabled() then
                Autotest.logf("intro fallback index=%s len=%d", tostring(index),
                    cached_first and #cached_first or 0)
            end
        end
    end
    if not cached_first or cached_first == "" then
        -- 0.6.122 决定性根治「目录点序章仍弹没有获取到正文」：
        -- 真机录屏坐实——序章/某章正文已渲染在屏，弹窗却在之后弹出，说明存在
        -- 第二次 openAtChapter 落到本分支。0.6.119 用「标题关键词」区分是否兜底，
        -- 但关键词永远枚举不全（无 url 的卷节点 / 有 url 但正文接口返回空的节点 /
        -- 参数快照丢失 book 简介的第二次调用），漏一个就弹窗 + return 中断换章。
        -- 正解：这里不再弹窗、不再 return —— 任何取不到正文的情况都用
        -- 「章节标题（退化到书名）」占位继续把文档打开，换章流程绝不中断。
        -- 用户看到的是一屏占位标题（可正常翻页/再切章），远好过打断式弹窗。
        -- 真实故障靠 dlog 落盘诊断（开关在「测试管理」里），不再用弹窗打断阅读。
        local ch = type(chapters) == "table" and chapters[index] or nil
        local title = ch and tostring(ch.title or ch.name or "") or ""
        local has_url = ch and (
            (type(ch.url) == "string" and ch.url ~= "")
            or (type(ch.chapterUrl) == "string" and ch.chapterUrl ~= ""))
        local fallback_title = title ~= "" and title or tostring(book.name or _("序章"))
        cached_first = "　　" .. fallback_title .. "\n"
        content_src = "placeholder"
        if Autotest.enabled() then
            Autotest.logf("final intro fallback index=%s title=%s", tostring(index), fallback_title)
        end
        if os.getenv("XREAD_DIAG") == "1" then
            print(string.format("[XREAD_DIAG] final_fallback index=%s title=%s has_url=%s len=%d",
                tostring(index), title, tostring(has_url), #cached_first))
        end
        self:dlogw("intro_fallback", "index=%s title=%s has_url=%s len=%d",
            tostring(index), title, tostring(has_url), #cached_first)
    end
    Perf.mark("at_content")
    -- 拼 HTML：把本地已有的后续分片一并带上，第二次打开基本是秒开。
    -- 用 HTML 而不是 TXT：crengine 支持 h2 换页（新章起新页、标题加大加粗）、
    -- 段落缩进与空白行折叠（见 chapterBlock/chapterHtmlHead）；h2 还能自动生成原生 TOC。
    -- 不写独立标题页：第 1 章直接从第 1 页开始。
    local parts = {
        chapterHtmlHead(book.name or ""),
    }
    local contig_end = index - 1
    for i = index, last do
        local ch_i = chapters[i]
        local text = self.chapter_cache:get(book, i, ch_i and ch_i.url)
        if not text then break end
        parts[#parts + 1] = chapterBlock(
            chapters[i] and chapters[i].title or ("第" .. i .. "章"), text)
        contig_end = i
    end
    local path = BOOK_DIR .. "/" .. bookCacheStem(book) .. "_" .. index .. ".html"
    local f = io.open(path, "w")
    if not f then
        self:showInfo(_("无法写入缓存文件"))
        self:_closeSwitchOverlay()
        return
    end
    local wrote = f:write(table.concat(parts))
    f:close()
    -- 写入失败（磁盘满/只读）时若不检查返回值，会留下 0 字节文件，
    -- 随后"打开"就是一本空书，而且看起来一切正常。
    if not wrote then
        pcall(os.remove, path)
        self:showInfo(_("写入缓存失败（可能磁盘已满）"))
        self:_closeSwitchOverlay()
        return
    end
    SHARED.book, SHARED.chapters, SHARED.index = book, chapters, index
    -- doc_last 必须是「真正写进文件的最后一章」：原来填的是计划范围的上界 last，
    -- 中途某章没缓存上时上界比实际大，TOC 条目数就和 doc_count 对不上，
    -- 页码→章节换算会走进比例兜底，显示成完全不相干的章节。
    SHARED.doc_first, SHARED.doc_last = index, math.max(index, contig_end)
    -- 0.6.105：file_last = 「磁盘文件里实际写入的最后一章」。
    -- 与 doc_last（当前已加载进阅读器的文档章数）分开：后台补章会把新章追加到文件，
    -- 但没有 hotReload 之前阅读器里的文档还是旧的，二者不能混用。
    SHARED.file_last = math.max(index, contig_end)
    SHARED.txt_path, SHARED.txt_size = path, fileSize(path)
    -- 0.6.138 全流程日志：文档拼装结果（写进文件的章节范围 / 体积 / 正文来源）
    self:dlog("open_html", "path=%s src=%s chapters=%d..%d bytes=%d first_len=%d",
        tostring(path), tostring(content_src or "?"), index, math.max(index, contig_end),
        tonumber(SHARED.txt_size) or 0, #tostring(cached_first or ""))
    Perf.mark("at_written")
    Perf.finish("open_at_chapter")
    if os.getenv("XREAD_AUTOTEST") == "opentime" then
        Autotest.log("opentime: html_written=" .. autotest_now())
    end
    -- 进度上报异步化：不让它阻塞文档打开（失败也不影响阅读）
    UIManager:scheduleIn(0.5, function()
        self:dlogd("sync_open_report", "submit chapter=%d zero=%d", index, index - 1)
        pcall(function()
            self.client:saveBookProgress(book, index - 1)
            -- 同步写进书架缓存，首页「最近阅读」立即指向本书的最新进度
            -- 同时记下时间戳：首页排序与进度同步都靠它判断"谁更新"
            pcall(function()
                self.meta_cache:updateShelfProgress(book.bookUrl or book.name, index - 1, os.time())
            end)
        end)
    end)
    -- 开书全程静默：不再弹「已就绪 X 章 / 正在打开」提示
    -- 剩余章节后台补，退出书籍即中断
    if contig_end < bg_last then
        startBg{
            client = self.client,
            cache = self.chapter_cache,
            book = book,
            chapters = chapters,
            path = path,
            start_index = index,
            end_index = contig_end,
            next = contig_end + 1,
            last = bg_last,
        }
    end
    -- 首页/书架保留在窗口栈里当底衬：ReaderUI 是 covers_fullscreen 的，
    -- 盖上去后它们不会被画出来；反过来若在这里先关掉，KOReader 的
    -- 文件管理器会露出一帧（真机表现为点书闪一下 xread_books 目录）。
    -- 返回首页/书架时会直接复用，也不需要重新取书架。
    -- 0.6.101：后台预缓存「上一章」正文到磁盘 chapter_cache（不写进当前 HTML、
    -- 不动打开定位、不弹提示、不改变「浏览器缓存预加载章节数」配置）。
    -- 这样正文里点工具栏「上一章」时，openAtChapter 的 chapter_cache:get 命中，
    -- 直接拼进文档秒开，不必再联网抓。失败静默，下次开书再补。
    self:_precachePrevChapter(book, chapters, index)
    -- 取消还在排队的封面下载：让开书前的网络/事件循环不被封面任务占着
    self._cover_generation = (self._cover_generation or 0) + 1
    -- 0.6.149（D11/跳章落点）：跳章/续章必须落到「目标章第一页」。
    -- 每章是一个独立 html，crengine 的 sidecar 会记住这个文件上次读到的页码，
    -- 于是目录点第 300 章可能落在 300 文件的上次页码（实测 58/58），
    -- 随后 pageChapterIndex 按页码算出 304 章 —— 用户看到的就是「跳章不准、错章」。
    -- 开书（恢复进度）不传 land，继续沿用 sidecar 的续读页码；只有显式跳章才强制落章首。
    if land ~= "end" then
        local force = (land == "start")
        local inner_after = after_open
        after_open = function()
            if inner_after then pcall(inner_after) end
            self:_landingAtChapterStart(index, force)
        end
    end
    self:_openHtmlSeamless(path, after_open)
end

--- 0.6.101：开书后把「上一章」正文静默抓进 chapter_cache。
-- 只在真的存在上一章、且本地还没缓存时抓；用 fork 子进程避免阻塞 UI，
-- 父子进程共享文件系统，子进程直接 put 到 chapter_cache，主线程非阻塞轮询回收。
-- 与「浏览器缓存预加载章节数」（往后 N 章）完全独立，互不干扰。
function XRead:_precachePrevChapter(book, chapters, index)
    -- 0.6.116：往前跳过 isVolume 卷标题（无正文），预缓存真正可读的上一章
    local prev = XUtil.resolveReadableIndex(chapters, index - 1, -1)
    if not prev or prev < 1 or type(chapters) ~= "table" or not chapters[prev] then return end
    local cache, client = self.chapter_cache, self.client
    if not cache or not client then return end
    -- 已缓存就跳过（jumpToChapter 往回翻时上一章往往已在缓存里）
    local ok_has, cached = pcall(function()
        return cache:has(book, prev, chapters[prev] and chapters[prev].url)
    end)
    if ok_has and cached then
        self:dlogd("precache_prev", "skip index=%d reason=cached", prev)
        return
    end
    self:dlogd("precache_prev", "begin index=%d", prev)
    self:_scheduleNetJob(2.5, function()
        -- 书没真正打开 / 已经换了别的书：放弃，避免给不相关的书写缓存
        if not SHARED.open_path or SHARED.book ~= book then return end
        local b, ch = book, chapters[prev]
        local ok_fork, pid = pcall(ffiutil.runInSubProcess, function()
            local ok, content = pcall(function()
                return client:getBookContent(ch, b)
            end)
            if ok and type(content) == "string" and content ~= "" then
                pcall(function() cache:put(b, prev, content, ch and ch.url) end)
            end
        end, false)
        if not (ok_fork and type(pid) == "number") then
            logger.warn("xread precache prev fork failed:", tostring(pid))
            return
        end
        local function poll()
            if not ffiutil.isSubProcessDone(pid, false) then
                UIManager:scheduleIn(0.3, poll)
                return
            end
            if Autotest.enabled() then
                Autotest.log("precache prev chapter done index=" .. tostring(prev))
            end
            -- 0.6.116：上一章缓存由子进程写盘，主进程在这里主动刷新目录页灰底
            if SHARED.catalog_cache_notify then pcall(SHARED.catalog_cache_notify) end
        end
        UIManager:scheduleIn(0.3, poll)
    end)
end

-- 0.6.116：开书加速——本地无当前章正文时，fork 子进程「并行」抓正文写 chapter_cache。
-- 原来点书后：探活(2.5s) → 云同步 → openAtChapter 里同步 getBookContentRaw(最长 15s+重试)，
-- 全程串行阻塞 UI（表现为点书后要等好几秒）。这里在拿到目录、确定 start 后立刻把正文
-- 抓取丢进子进程，和探活/云同步并行；等 openAtChapter 时 chapter_cache:get 多半已命中，
-- 只剩拼 HTML + 打开（毫秒级），首屏更快。失败静默，openAtChapter 会走原来的同步兜底。
-- 注意：云同步会改 start，故仅在未开启云同步时预取；否则预取的可能不是最终章而白费。
function XRead:_prefetchCurrentContent(book, chapters, index, force)
    -- force=true：调用方（跳章 / 跨批续章）已经确定了目标章，不存在「云同步会改写
    -- start」的问题，必须预取，否则调用方只能同步抓正文 —— 真机上就是
    -- 「向后翻页卡住一段时间才看到翻页成功」。
    if self:syncOnOpenEnabled() and not force then
        self:dlogd("prefetch_cur", "skip index=%d reason=sync_on_open", index or 0)
        return
    end
    if type(chapters) ~= "table" or not chapters[index] then return end
    local cache, client = self.chapter_cache, self.client
    if not cache or not client then return end
    -- 已缓存就不用预取
    if cache:has(book, index, chapters[index] and chapters[index].url) then
        self:dlogd("prefetch_cur", "skip index=%d reason=cached", index)
        return
    end
    local b, ch = book, chapters[index]
    local key = tostring(b.bookUrl or b.name or "") .. "#" .. tostring(index)
    -- 0.6.149（D12）：在途任务从「单槽」改成按 book#index 的小表（上限 3 条）。
    -- 单槽的毛病：跳章 A→B 时 B 的任务直接覆盖 A，A 的 poll 闭包还活着、A 的子进程
    -- 也还在跑，回收与判断都对不上号；反过来 B 想复用 A 的槽又只能看 key 猜。
    -- 现在按 key 取、按 key 清，超限时显式把最旧那条 terminate + 异步 waitpid，
    -- 不再留下没有回收的僵尸。
    local tasks = SHARED._prefetch_tasks
    if not tasks then tasks = {}; SHARED._prefetch_tasks = tasks end
    local cur = tasks[key]
    if cur and not cur.done then return end
    -- 0.6.139：子进程里必须先判「是不是漫画」，再决定要不要写文本缓存。
    -- 原来是直接 getBookContent（内部 toText）→ put。漫画的 HTML 转出来就是
    -- "[图 1][图 2]…"，一旦落盘：openAtChapter 认为「本章已有正文」→ 跳过数图片
    -- → 漫画被当小说渲染成一屏 [图 N]，而且清缓存前永远坏下去
    -- （真机「漫画有时有图、有时一直等也没有图」就是这个竞态）。
    -- 现在：数到 >= 2 张图 → 只写漫画标记文件，绝不碰文本缓存。
    local ok_fork, pid = pcall(ffiutil.runInSubProcess, function()
        local ok, html = pcall(function() return client:getBookContentRaw(ch, b) end)
        if not (ok and type(html) == "string" and html ~= "") then return end
        local urls = client:extractImageUrls(html)
        if looksLikeComic(html, urls) then
            writeComicMark(b, "images=" .. tostring(#urls))
            return
        end
        local content = client:toText(html)
        if content and content ~= "" then
            pcall(function() cache:put(b, index, content, ch and ch.url) end)
        end
    end, false)
    if not (ok_fork and type(pid) == "number") then
        logger.warn("xread current-content prefetch fork failed:", tostring(pid))
        return
    end
    -- 记录任务：_openChapterPrefetched 据此非阻塞等待正文落盘，避免 UI 线程同步抓
    local task = { key = key, pid = pid, done = false, t = os.time() }
    -- 小表上限 3：超出时把最旧的一条清掉并显式回收子进程
    local count, oldest_key, oldest = 0, nil, nil
    for k, v in pairs(tasks) do
        count = count + 1
        if not oldest or (tonumber(v.t or 0) < tonumber(oldest.t or 0)) then
            oldest_key, oldest = k, v
        end
    end
    if count >= 3 and oldest_key and oldest_key ~= key then
        tasks[oldest_key] = nil
        if oldest and oldest.pid then pcall(reapSubProcessAsync, oldest.pid, 1) end
        self:dlogd("prefetch_cur", "evict key=%s pid=%s", tostring(oldest_key),
            tostring(oldest and oldest.pid))
    end
    tasks[key] = task
    if Autotest.enabled() then
        Autotest.logf("prefetch current content started index=%s", tostring(index))
    end
    self:dlogd("prefetch_cur", "begin index=%d pid=%s", index, tostring(pid))
    local function poll()
        if not ffiutil.isSubProcessDone(pid, false) then
            UIManager:scheduleIn(0.2, poll)
            return
        end
        task.done = true
        -- 子进程写盘后主动刷新目录页灰底（若正好开着）
        if SHARED.catalog_cache_notify then pcall(SHARED.catalog_cache_notify) end
        self:dlogd("prefetch_cur", "done index=%d hit=%s comic=%s", index,
            tostring(cache:has(book, index)), tostring(isComicBook(book)))
        if Autotest.enabled() then
            Autotest.log("prefetch current content done index=" .. tostring(index))
        end
    end
    UIManager:scheduleIn(0.2, poll)
end

--- 0.6.117 开书 / 目录点章提速的核心：
--- 正文抓取放到子进程（_prefetchCurrentContent），这里只做「非阻塞等待」——
--- 每 0.2s 看一次缓存，正文一落盘就 openAtChapter（此时 chapter_cache 命中，秒开）。
--- 全程 UI 可交互、不冻结，也不再在 UI 线程重复同步 getBookContentRaw（12-15s）。
--- 子进程失败或 18s 仍未落盘则放弃等待，让 openAtChapter 走原来的同步兜底。
function XRead:_openChapterPrefetched(book, chapters, index, after_open, land)
    -- 0.6.118：doOpen 绝不能再套 runQuiet（Trapper:wrap）。
    -- 调用方 openBook 的 proceed 本身已在 runQuiet 里；异步 poll 回调执行时外层
    -- Trapper 上下文已结束，再 wrap 一层会让 openAtChapter 静默失败（真机表现为
    -- 「点一次书进不去，多点几次缓存命中走同步路径才行」）。这里用轻量 pcall 兜底即可。
    local function doOpen()
        local ok, err = pcall(function()
            self:openAtChapter(book, chapters, index, after_open, land)
        end)
        if not ok then
            logger.warn("xread openChapterPrefetched failed:", tostring(err))
            pcall(function() ProgressToast.close() end)
            local body, hint = readable_error_parts(tostring(err))
            self:showInfo{ title = _("失败"), msg = body, note = hint }
        end
    end
    local _hit_ch = chapters and chapters[index]
    if self.chapter_cache:has(book, index, _hit_ch and _hit_ch.url) then
        self:dlogd("open_chapter", "index=%d hit=cache", index)
        doOpen()
        return
    end
    -- 0.6.138：漫画的「正文」不是文本，章节缓存里永远不会有它。
    -- 继续走「子进程预取文本 + 轮询等缓存」只会白下一次 HTML 并多等几百毫秒，
    -- 直接进 openAtChapter 的漫画快速通道（本地有包就秒开，没有就只下这一话）。
    -- 0.6.139：判定改用 isComicBook（运行期标记 + 落盘标记），重启后同样有效。
    if isComicBook(book) then
        self:dlogd("open_chapter", "index=%d hit=comic", index)
        doOpen()
        return
    end
    -- 未缓存：启动/复用子进程预取
    -- 0.6.138：force=true —— 目标章已经由调用方敲定（不是「开书时可能被云同步改写」），
    -- 之前这里在开启「开书云同步」时拿不到预取任务，直接落到 doOpen 里同步抓正文，
    -- 于是每次跨批翻页 / 跳章都要卡一个 5~15s 的网络等待。
    self:_prefetchCurrentContent(book, chapters, index, true)
    local key = tostring(book.bookUrl or book.name or "") .. "#" .. tostring(index)
    local tasks = SHARED._prefetch_tasks
    local task = tasks and tasks[key]
    if not task or task.key ~= key then
        self:dlogw("open_chapter", "index=%d hit=none reason=no_prefetch_task", index)
        doOpen()   -- fork 不可用 / 云同步改写 start：走原同步兜底
        return
    end
    local function clearTask()
        if SHARED._prefetch_tasks and SHARED._prefetch_tasks[key] == task then
            SHARED._prefetch_tasks[key] = nil
        end
    end
    local tries = 0
    local function poll()
        if self.chapter_cache:has(book, index) then
            clearTask()
            self:dlogd("open_chapter", "index=%d hit=prefetch wait=%.1fs", index, tries * 0.2)
            doOpen()
            return
        end
        -- 0.6.139：子进程发现这是漫画只会写标记、不会写正文缓存 —— 干等 18s 毫无意义，
        -- 一看到标记就改走漫画通道（下载本话图片并打开 cbz）。
        if isComicBook(book) then
            clearTask()
            self:dlog("comic_open", "prefetch_mark index=%d wait=%.1fs", index, tries * 0.2)
            doOpen()
            return
        end
        -- 0.6.118：子进程已结束（done 或进程退出）即收敛，不再干等缓存；
        -- 正文为空的序章会在 openAtChapter 里走简介兜底。
        local alive = task.pid and not ffiutil.isSubProcessDone(task.pid, false)
        if task.done or not alive or tries > 90 then   -- 18s 兜底
            clearTask()
            self:dlogw("open_chapter", "index=%d hit=none reason=%s wait=%.1fs", index,
                task.done and "prefetch_empty" or (not alive and "proc_exit" or "timeout"), tries * 0.2)
            doOpen()
            return
        end
        tries = tries + 1
        UIManager:scheduleIn(0.2, poll)
    end
    UIManager:scheduleIn(0.2, poll)
end

-- ---------- 后台静默缓存 ----------
local bgStep
local function scheduleBg(delay)
    UIManager:scheduleIn(delay or 1.2, function() bgStep() end)
end
local function stopBg(reason)
    local job = BG.job
    BG.job = nil
    SHARED.cache_visual = nil
    -- 后台静默缓存也在顶部同步图标显示「缓存中」；结束即回落（带最短展示时长）。
    pcall(function() ActivityStatus.clear() end)
    -- 阅读中后台缓存跑完也不能恢复「文档结束」动作：
    -- 否则读到本批末尾（3 章）时 KOReader 会执行原生结束动作，
    -- 真机表现为连续点下一页突然闪回书架/文件管理器。
    -- 只有真正退出书籍（onCloseDocument / closed book）才恢复。
    if not job then return end
    job.stopped = true
    -- 收掉抓取子进程（若还在跑），并真正回收（waitpid）避免僵尸。
    -- 原来只调 terminateSubProcess 而不再 waitpid：SIGKILL 之后内核不会自动
    -- 回收，defunct 条目会一直挂到 KOReader 退出。
    if job.proc_pid then
        pcall(reapSubProcess, job.proc_pid, true)
    end
    if job.progress_file then pcall(os.remove, job.progress_file) end
    -- 注意：进度只按“用户实际打开的章”保存（openAtChapter 里写过一次），
    -- 这里不能写 end_index，否则只是后台多缓存了几章，进度就会被推到很后面。
    logger.info("xread bg cache stop:", tostring(reason or ""),
        "cached to chapter", tostring(job.end_index))
end
-- 抓取 worker：fork 子进程逐章请求后端并落盘，主进程完全不阻塞（修复缓存期间点击无响应）。
-- 子进程每完成一章，原子重写进度文件（先写 .tmp 再 rename），主进程 bgStep 每 1.2s 读一次。
local function spawnWorker(job)
    local prog_file = job.path .. ".bgprog"
    -- 先写一版基线进度，避免子进程首章完成前主进程读到旧/空文件
    do
        local f = io.open(prog_file .. ".tmp", "w")
        if f then
            f:write(string.format("next=%d ok=%d fail=%d end_index=%d",
                job.next, job.ok or 0, job.failed or 0, job.end_index or 0))
            f:close()
            os.rename(prog_file .. ".tmp", prog_file)
        end
    end
    job.progress_file = prog_file
    local ok_fork, pid = pcall(ffiutil.runInSubProcess, function()
        local n_ok, n_fail, end_i = job.ok or 0, job.failed or 0, job.end_index or 0

        local function writeProg(next_i, done)
            local f = io.open(prog_file .. ".tmp", "w")
            if not f then return end
            f:write(string.format("next=%d ok=%d fail=%d end_index=%d %s",
                next_i, n_ok, n_fail, end_i, done and "DONE" or ""))
            f:close()
            os.rename(prog_file .. ".tmp", prog_file)
        end
        local i = job.next
        while i <= job.last do
            local ch = job.chapters[i]
            local okc, content = pcall(job.client.getBookContent, job.client, ch, job.book)
            if okc and type(content) == "string" and content ~= "" then
                pcall(job.cache.put, job.cache, job.book, i, content)
                local f = io.open(job.path, "a")
                if f then
                    f:write(chapterBlock(ch.title or ("第" .. i .. "章"), content))
                    f:close()
                end
                n_ok = n_ok + 1
                end_i = i
            else
                n_fail = n_fail + 1
                logger.warn("xread bg worker chapter failed:", i, tostring(content))
            end
            i = i + 1
            writeProg(i, i > job.last)
        end
    end, false)
    if ok_fork and pid then
        job.proc_pid = pid
    else
        -- fork 不可用（极端环境）：降级为主进程逐章模式（老行为，会短暂阻塞 UI）
        job.proc_pid = nil
        logger.warn("xread bg worker fork failed:", tostring(pid))
    end
end
bgStep = function()
    local job = BG.job
    if not job then return end
    if job.stopped then BG.job = nil; return end
    -- 书还没真正打开：等一会儿；始终没打开就放弃
    if not SHARED.open_path then
        job.waits = (job.waits or 0) + 1
        if job.waits > 15 then
            stopBg("reader never opened")
        else
            scheduleBg(2)
        end
        return
    end
    -- 用户已经退出这本书 / 换了别的书：立刻中断
    if SHARED.open_path ~= job.path then
        stopBg("left book")
        return
    end
    if job.next > job.last then
        stopBg("done")
        return
    end
    -- fork 失败的降级路径：老逻辑主进程同步抓一章（会短暂阻塞 UI，但功能可用）
    if not job.proc_pid then
        local i = job.next
        local ch = job.chapters[i]
        SHARED.cache_visual = {
            book_url = job.book and job.book.bookUrl,
            active = i,
            last = job.last,
        }
        local ok, content = pcall(function() return job.client:getBookContent(ch, job.book) end)
        if ok and content and content ~= "" then
            job.cache:put(job.book, i, content, ch and ch.url)
            local f = io.open(job.path, "a")
            if f then
                f:write(chapterBlock(ch.title or ("第" .. i .. "章"), content))
                f:close()
            end
            job.end_index = i
            -- 0.6.105：补章只更新「磁盘文件章数」file_last，不动 doc_last。
            -- doc_last 代表「当前已加载进阅读器的文档章数」，只在 hotReload 成功后才推进，
            -- 否则 0.6.104 那样边补边改会让 pageChapterIndex 换算错位。
            SHARED.file_last = math.max(SHARED.file_last or 0, job.end_index)
            job.ok = (job.ok or 0) + 1
        else
            job.failed = (job.failed or 0) + 1
            logger.warn("xread bg cache chapter failed:", i, tostring(content))
        end
        job.next = i + 1
        job.progress_done = (job.ok or 0) + (job.failed or 0)
        if job.on_progress then pcall(job.on_progress, job) end
        if job.want_reload then
            job.want_reload = false
            SHARED.txt_size = fileSize(job.path)
            local ui = SHARED.ui
            UIManager:nextTick(function() hotReload(ui, job.path) end)
        end
        if job.next > job.last then
            if job.on_done then pcall(job.on_done, job) end
            stopBg("done")
            -- 后台缓存完成不再弹窗打扰阅读（目录页高亮已足够提示）
            return
        end
        scheduleBg(1.2)
        return
    end
    -- 子进程模式：读进度文件推进状态（UI 线程只做文件读取，毫秒级，不阻塞点击）
    local changed, done = false, false
    if job.progress_file then
        local f = io.open(job.progress_file, "r")
        if f then
            local s = f:read("*a") or ""
            f:close()
            local next_i = tonumber(s:match("next=(%d+)"))
            local ok_n   = tonumber(s:match("ok=(%d+)"))
            local fail_n = tonumber(s:match("fail=(%d+)"))
            local end_i  = tonumber(s:match("end_index=(%d+)"))
            done = s:find("DONE", 1, true) ~= nil
            if ok_n and next_i then
                if ok_n ~= (job.ok or 0) or fail_n ~= (job.failed or 0) or (end_i or 0) ~= (job.end_index or 0) then
                    job.ok, job.failed = ok_n, fail_n
                    if end_i then
                        job.end_index = end_i
                        -- 0.6.105：同降级路径，补章只推进磁盘文件章数 file_last，
                        -- doc_last 留到 hotReload 成功后同步（见 feature_quick_actions）。
                        SHARED.file_last = math.max(SHARED.file_last or 0, end_i)
                    end
                    changed = true
                end
                if next_i ~= (job.next or 0) then
                    job.next = next_i
                    changed = true
                end
            end
        end
    end
    -- 目录页预加载高亮状态：active = 正在下载的那一章（cache_visual.lua 侧读取）
    SHARED.cache_visual = (job.next <= job.last) and {
        book_url = job.book and job.book.bookUrl,
        active = job.next,
        last = job.last,
    } or nil
    if changed then
        job.progress_done = (job.ok or 0) + (job.failed or 0)
        if job.on_progress then pcall(job.on_progress, job) end
        -- 0.6.138 全流程日志：补章进度里程碑（每 10 章一条，避免 1.2s 一条刷爆日志）
        if (job.end_index or 0) >= (job.logged_at or 0) + 10 then
            job.logged_at = job.end_index
            logger.info("xread bg cache progress", tostring(job.end_index) .. "/" .. tostring(job.last),
                "ok=" .. tostring(job.ok or 0), "fail=" .. tostring(job.failed or 0))
        end
        -- 0.6.116：子进程写盘后，主进程立即刷新目录页灰底（严格跟随缓存）
        if SHARED.catalog_cache_notify then pcall(SHARED.catalog_cache_notify) end
    end
    -- 用户已经读到本批末尾、正在等新章节：补上章后热加载
    if job.want_reload and changed then
        job.want_reload = false
        SHARED.txt_size = fileSize(job.path)
        local ui = SHARED.ui
        UIManager:nextTick(function() hotReload(ui, job.path) end)
    end
    if done or job.next > job.last then
        if job.on_done then pcall(job.on_done, job) end
        stopBg("done")
        -- 后台缓存完成不再弹窗打扰阅读（目录页高亮已足够提示）
        return
    end
    -- 子进程异常退出且未写 DONE（崩溃/被系统杀）：重启一次继续，最多 2 次
    if ffiutil.isSubProcessDone(job.proc_pid) then
        job.restarts = (job.restarts or 0) + 1
        if job.restarts > 2 then
            stopBg("worker died")
            return
        end
        spawnWorker(job)
    end
    scheduleBg(1.2)
end
function startBg(job)
    stopBg("replaced")
    BG.job = job
    -- 0.6.138 全流程日志：后台补章任务起（范围 + 章数）
    logger.info("xread bg cache start", tostring(job.next) .. ".." .. tostring(job.last),
        "path=" .. tostring(job.path))
    job.ok = job.ok or 0
    job.failed = job.failed or 0
    SHARED.cache_visual = nil
    disableEndPopup()
    -- 后台静默缓存：无进度卡，但顶部同步图标显示「缓存中」，让用户看得见在干活。
    pcall(function() ActivityStatus.set(_("缓存中")) end)
    spawnWorker(job)
    scheduleBg(2.5)   -- 先让阅读器把书打开、首屏排好版
end
function XRead:startCacheMore(count)
    local book, chapters = SHARED.book, SHARED.chapters
    local path = SHARED.txt_path
    if not book or not chapters or not path then
        return false, _("当前书无法缓存")
    end
    local index = SHARED.index or 1
    local cached = self:countCachedAhead(book, chapters, index)
    local from = index + cached
    if from > #chapters then
        return false, _("剩余章节已全部缓存")
    end
    local last = math.min(from + count - 1, #chapters)
    local total = last - from + 1
    -- 0.6.138 全流程日志：手动「缓存更多」
    self:dlog("cache_more", "begin from=%d to=%d count=%d", from, last, total)
    local panel = SHARED.panel
    startBg{
        client = self.client,
        cache = self.chapter_cache,
        book = book,
        chapters = chapters,
        path = path,
        start_index = from,
        end_index = from - 1,
        next = from,
        last = last,
        manual = true,
        on_progress = function(job)
            if panel and SHARED.panel == panel then
                panel:setCacheHint(T(_("缓存中 %1/%2"),
                    tostring(job.progress_done or 0), tostring(total)))
            end
        end,
        on_done = function()
            if panel and SHARED.panel == panel then
                panel:setCacheHint(self:cacheHintText(book, chapters, index))
            end
        end,
    }
    return true
end
function XRead:cacheHintText(book, chapters, index)
    local cached = self:countCachedAhead(book, chapters, index)
    local remain = #chapters - index + 1
    -- 两件事必须分清，否则用户会以为"缓存"= 下载到本机：
    --   ① 本地已预取到设备的章节数（countCachedAhead，只 stat）
    --   ② 点这个按钮做的是「把整本缓存到服务器」（cacheBookSSE）
    -- 0.6.150（D13）：漫画的单位是「话」，小说是「章」，别再混用。
    local comic = false
    pcall(function() comic = isComicBook(book) and true or false end)
    local unit = comic and _("话") or _("章")
    if cached >= remain then return _("本地已全部缓存 · 点按同步整本到服务器") end
    return T(_("本地已缓存 %1/%2 %3 · 点按同步整本到服务器"),
        tostring(cached), tostring(remain), unit)
end
-- 面板里点“缓存后续章节”：从当前章往后补 N 章，进度实时回显在面板上
-- 只做存在性检查（has，一次 stat），不读正文（get 会把整章读进内存）。
-- 这个函数每次打开工具栏、每次缓存进度回调都会跑，原来用 get 时
-- 已缓存 200 章 = 读 200 个文件 + 200 次目录 hash，是工具栏"点一下才出来"的主因。
-- 另加扫描上限：整本都已缓存时不必真的数完 3000 章。
local COUNT_CACHED_MAX_SCAN = 500

--- 漫画包路径：一话一包 <BOOK_DIR>/<stem>_<index>.cbz
-- 与 feature_book_cache 里的 comicPathOf 保持同一命名口径。
local function comicPackPath(book, i)
    return BOOK_DIR .. "/" .. bookCacheStem(book) .. "_" .. tostring(i) .. ".cbz"
end

function XRead:countCachedAhead(book, chapters, index)
    local n = 0
    local last = math.min(#chapters, index + COUNT_CACHED_MAX_SCAN - 1)
    -- 0.6.150（D13）：漫画缓存是「一话一包」的 .cbz，不是章节 .txt 分片。
    -- 旧实现只查 chapter_cache:has（文本分片），漫画因此永远显示 0/N，
    -- 即使后台已经预取好几话，用户也会以为预取没生效、反复点「缓存」。
    local comic = false
    pcall(function() comic = isComicBook(book) and true or false end)
    if comic then
        local okcc, ComicCache = pcall(require, "xread.comic_cache")
        for i = index, last do
            local p = comicPackPath(book, i)
            local good
            if okcc and ComicCache then
                -- 完整包 = 文件在 + .done 在（下齐了才 markDone）
                good = ComicCache.packOk(p) and ComicCache.hasDone(p)
            else
                good = (lfs.attributes(p, "mode") == "file")
            end
            if good then n = n + 1 else break end
        end
        return n
    end
    if not self.chapter_cache then return 0 end
    for i = index, last do
        if self.chapter_cache:has(book, i) then n = n + 1 else break end
    end
    return n
end
-- ---------- 第三步：miuread 阅读工具栏（视觉层，数据仍走 xread） ----------
-- 用 xread 自有状态构造 miuread reader_toolbar 的 opts；读什么/跳到哪全部走 xread。

function XRead:buildMiuiToolbarOptions(book, chapters, index, font_size)
    local total = #chapters
    local percent = total > 0 and math.floor(index / total * 100 + 0.5) or 0
    local name = book.name or _("未知书籍")

    local function chapterLabel()
        -- 工具栏左下格显示「当前章节名」（单行截断），章号由中间位置格承担；
        -- 书名改到第二行标题位显示
        local ch = chapters[index]
        local t = ch and (ch.title or ch.name)
        if t and tostring(t) ~= "" then return tostring(t) end
        return T(_("第 %1 章"), tostring(index))
    end

    local function chapterNo()
        -- 0.6.147：中间位置格用「标题里的章号」，与目录行的编号同源。
        -- 章节表第一条是「序章」这类无编号条目时，列表位置会比标题章号大 1，
        -- 以前工具栏写 421、目录写第420章，看着像错章。取不到就退回列表位置。
        local ch = chapters[index]
        local t = ch and (ch.title or ch.name)
        local ok, n = pcall(function() return CatalogView.chapterNo(t) end)
        if ok and tonumber(n) then return tonumber(n) end
        return index
    end

    local function fontLabel()
        local f = self.ui and self.ui.font
        local v = f and f.configurable and tonumber(f.configurable.font_size)
        return tostring(v or font_size)
    end
    -- 行距：crengine 的 setInterlineSpacePercent，100% 就是原生行距。
    -- 原来这里的 ± 没有回调，只有文字「原生」两个字，点了没有任何反应。
    local function currentLineSpacing()
        local v
        pcall(function()
            local f = self.ui and self.ui.font
            v = f and f.configurable and tonumber(f.configurable.line_spacing)
        end)
        return v or 100
    end

    local function spacingLabel()
        local v = currentLineSpacing()
        -- 100% 就是原生行距，但统一显示成百分比，避免出现「原生」这种
        -- 和其它档位不同类的文案（用户反馈菜单里应显示为 100%）。
        return tostring(v) .. "%"
    end
    local battery_label = ""
    pcall(function()
        if Device:hasBattery() then
            local powerd = Device:getPowerDevice()
            local level = powerd and powerd:getCapacity()
            if level then battery_label = tostring(math.max(0, math.min(100, math.floor(level + 0.5)))) .. "%" end
        end
    end)
    -- 昵称跟在「首页」按钮后单独占一格：拼进 home_label 时昵称一长就折行，
    -- 看着像「首页」和昵称挤在一起。第二行标题位显示书名，左下格显示当前章节名。
    local nickname = tostring(self:getSetting("nickname", "") or "")
    if nickname == "" then nickname = tostring(self:getSetting("username", "") or "") end
    if nickname == "" then nickname = _("书友") end
    local health_text = _("已连接")
    if self._health_ok == false then health_text = _("已断开") end
    local opts = {
        header = {
            home_label = _("首页"),
            nickname_label = nickname,
            title = name,
            time_label = os.date("%H:%M"),
            battery_label = battery_label,
            chapter_label = chapterLabel(),
            location_label = T(_("第 %1 / %2 章"), tostring(chapterNo()), tostring(total)),
            progress_label = tostring(percent) .. "%",
            wifi_callback = nil,
            sync_label = health_text,
            sync_callback = function() self:syncProgress() end,
            home_callback = function() self:closeBookToHome() end,
            more_callback = function() self:showMorePanel() end,
            book_callback = function() self:showBookCatalog(book) end,
            chapter_callback = function() self:showReaderCatalog() end,
            progress_callback = function() self:showReaderCatalog() end,
        },
        actions = {
            { icon = "toc", label = _("目录"), callback = function() self:showReaderCatalog() end },
            -- 「缓存」= 让后端把整本书缓存到服务器（cacheBookSSE, count=0）；
            -- 长按才换书。本地后续章节的预取仍由开书后的后台任务负责。
            { icon = "cache", label = _("缓存"), value = self:cacheHintText(book, chapters, index),
                callback = function()
                    -- 缓存多少章由「设置 → 缓存管理 → 服务器缓存预加载章节数」决定；
                    -- 用户把 50/100/全部 全部取消（不缓存）时，这里先引导去首页设置。
                    local count = self:cacheDepthCount()
                    if count == nil then
                        MessageBox.show{
                            msg = _("请设置服务器预缓存章节数"),
                            note = _("到首页「设置」里选择缓存深度后再试。"),
                            sticky = true,
                            dismissable = false,
                            buttons = { { text = _("知道了") } },
                        }
                        return
                    end
                    local msg, note
                    if count == 0 then
                        msg = T(_("让服务器缓存「%1」的全部章节？"), book.name or "")
                    else
                        msg = T(_("让服务器缓存「%1」的 %2 章？"),
                            book.name or "", tostring(count))
                    end
                    note = _("缓存后阅读秒开，失败会提示。")
                    if Autotest.enabled() then
                        Autotest.log("cache_confirm ok=缓存")
                    end
                    MessageBox.confirm{
                        title = _("缓存书籍"),
                        msg = msg,
                        note = note,
                        ok_text = _("缓存"),
                        callback = function(ok)
                            if ok then self:doCacheBook(book, count) end
                        end,
                    }
                end,
                hold_callback = function() self:chooseBookToCache() end },
            -- 「下载」= 把整本书导出 EPUB 到 Kindle/KOReader 本地文档目录
            { icon = "download", label = _("下载"), callback = function() self:downloadBookToDevice(book) end },
            -- 正文里的「删除」= 删除当前这本书（后端书架 + 本地缓存）
            { icon = "trash", label = _("删除"), callback = function() self:removeBookFlow(book) end },
            { icon = "library", label = _("书架"), callback = function() self:closeBookToShelf() end },
        },
        typeset = {
            font = {
                label = _("字号"), value = fontLabel(),
                callback = function() self:showBookSettingsPanel() end,
                on_decrease = function() self:changeFontSize(-1); return fontLabel() end,
                on_increase = function() self:changeFontSize(1); return fontLabel() end,
            },
            spacing = {
                label = _("行距"), value = spacingLabel(),
                callback = function() self:showBookSettingsPanel() end,
                on_decrease = function() self:changeLineSpacing(-10); return spacingLabel() end,
                on_increase = function() self:changeLineSpacing(10); return spacingLabel() end,
            },
        },
        device_actions = {
            -- 正文夜晚只管当前这本书：月亮=这本书日间，太阳=这本书夜晚。
            -- 它不切换 Screen 的整屏反色，所以菜单和弹出页保持原样。
            { icon = self:_bookNightOn() and "sun" or "night",
              label = _("夜晚"), callback = function() self:toggleBookNightMode() end },
            -- 「刷新」= 重载当前章节 + 全屏重绘。原来只 setDirty("all","full")，
            -- 没有任何数据动作，用户点了看不出区别（只当残影清除用）。
            -- 现在会热重载当前章文件：后台追加的新章节、被换源替换过的正文
            -- 都能立刻看到；漫画/EPUB 这类整本打包的格式不重载（重新解析
            -- 整本要好几秒），只做全屏重绘。实现见 refreshCurrentChapter。
            { icon = "refresh", label = _("刷新"),
              callback = function() self:refreshCurrentChapter() end },
            { icon = "sync", label = _("切换"), callback = function() self:switchBookSource() end },
            { icon = "settings", label = _("设置"), callback = function() self:showBookSettingsPanel() end },
        },
    }
    return opts
end

function XRead:showMiuiToolbar()
    local book, chapters = SHARED.book, SHARED.chapters
    if not book or not chapters or #chapters == 0 then
        self:showInfo(_("这本书不是从阅读X打开的"))
        return
    end
    -- 面板已关闭（点了按钮/点外部收起）时清掉残留引用，否则会一直挡住重新呼出
    if SHARED.panel then
        if SHARED.panel.closed then SHARED.panel = nil else return end
    end
    -- 0.6.137：翻页后 SHARED.index 是在 0.3s 防抖里才更新的（_refreshReaderChromeFromPage）。
    -- 用户在防抖窗口内呼出工具栏时，SHARED.index 还是上一章的，工具栏会显示成隔壁章
    -- （真机反馈：正文实际 264 章，工具栏 263 章）。这里先同步重算一次再用。
    pcall(function()
        if self._refreshReaderChromeFromPage then self:_refreshReaderChromeFromPage() end
    end)
    local index = math.max(1, math.min(SHARED.index or 1, #chapters))
    local font_size = 22
    pcall(function()
        local f = self.ui and self.ui.font
        if f and f.configurable and f.configurable.font_size then
            font_size = tonumber(f.configurable.font_size) or font_size
        end
    end)
    local opts = self:buildMiuiToolbarOptions(book, chapters, index, font_size)
    local panel, err = ReaderToolbar.show(opts, "xread-" .. tostring(SHARED.open_path or "reader"))
    Perf.finish("quick_panel", "ok=" .. tostring(panel ~= nil))
    if not panel then
        logger.warn("xread miui toolbar failed:", tostring(err))
        self:showInfo(_("工具栏打开失败，已改用旧面板"))
        return self:_showLegacyQuickPanel()
    end
    -- 打开后只回显已知连接状态，不在 UI 线程重新探测。
    -- 原来这里每呼出一次工具栏就同步打 2 个请求（各 3s 超时，最坏阻塞 6s），
    -- 表现就是「点正文中央，工具栏好几秒才响应」。状态由首页心跳维护（60s 一次），
    -- 只有从未探测过（nil）时才在后台补一次。
    UIManager:scheduleIn(0.5, function()
        if not panel or panel.closed then return end
        local healthy = self._health_ok
        if healthy == nil then
            local ok_h, res = pcall(function() return self.client:health() end)
            healthy = ok_h and res and res.isSuccess ~= false
            self._health_ok = healthy
        end
        -- 走统一状态通道：若此刻有后台操作，同步图标优先显示「×中」，
        -- 否则回落到已连接/已断开。避免固定回写覆盖掉操作状态。
        pcall(function() ActivityStatus.setBase(healthy and _("已连接") or _("已断开"), healthy) end)
        pcall(function() ActivityStatus.refresh() end)
    end)
    -- 兼容旧缓存回显机制：toolbar 把提示写到“位置”一栏
    panel.setCacheHint = function(_, text)
        local header = panel.opts and panel.opts.header
        if header then
            header.location_label = tostring(text or "")
            -- 关键：面板收起时只更新文本，绝不能调 updateFromOptions——
            -- 它内部会把 self.closed 置回 false，把已收起的工具栏“复活”，
            -- 结果是后台缓存期间面板反复拦截点击（表现为点了没反应）。
            if panel.closed then return end
            -- 节流：缓存进度每完成一章就回调一次，逐章都整块重排 + 区域重绘
            -- 会让工具栏在后台缓存期间反复闪。1s 内只刷一次足够。
            local now = os.time()
            if panel._hint_last_t == now then return end
            panel._hint_last_t = now
            pcall(function()
                if panel.updateFromOptions then panel:updateFromOptions(panel.opts) end
            end)
        end
    end
    SHARED.panel = panel
end

function XRead:showQuickPanel()
    Perf.begin("quick_panel")
    local book, chapters = SHARED.book, SHARED.chapters
    if not book or not chapters or #chapters == 0 then
        self:showInfo(_("这本书不是从阅读X打开的"))
        return
    end
    -- 面板已关闭（点了按钮/点外部收起）时清掉残留引用，否则会一直挡住重新呼出
    if SHARED.panel then
        if SHARED.panel.closed then SHARED.panel = nil else return end
    end
    if os.getenv("XREAD_PANEL_LEGACY") ~= "1" then
        return self:showMiuiToolbar()
    end
    return self:_showLegacyQuickPanel()
end

function XRead:_showLegacyQuickPanel()
    local index = math.max(1, math.min(SHARED.index or 1, #chapters))
    local font_size = 22
    pcall(function()
        local f = self.ui and self.ui.font
        if f and f.configurable and f.configurable.font_size then
            font_size = tonumber(f.configurable.font_size) or font_size
        end
    end)
    local panel
    panel = QuickPanel:new{
        book = book,
        chapters = chapters,
        index = index,
        font_size = font_size,
        cache_hint = self:cacheHintText(book, chapters, index),
        on_catalog = function() self:showReaderCatalog() end,
        on_cache = function()
            local max_chapters = tonumber(self:getSetting("max_chapters", "3")) or 3
            if max_chapters < 1 then max_chapters = 1 end
            local ok, msg = self:startCacheMore(max_chapters)
            if not ok then panel:setCacheHint(msg) end
        end,
        on_stats = function() self:showReadingStats() end,
        -- 正文菜单里的夜晚按钮只作用于当前书籍，不影响菜单/弹出页
        on_night = function() self:toggleBookNightMode() end,
        on_prev_chapter = function() self:jumpChapter(-1) end,
        on_next_chapter = function() self:jumpChapter(1) end,
        on_seek_chapter = function(ratio)
            local target = math.max(1, math.min(#chapters,
                math.floor(ratio * #chapters + 0.5)))
            if target ~= index then self:jumpToChapter(target) end
        end,
        on_reload = function() self:reloadCurrent() end,
        on_sync = function() self:syncProgress() end,
        on_settings = function() self:showSettings() end,
        on_shelf = function() self:closeBookToShelf() end,
        on_font = function(delta) self:changeFontSize(delta) end,
        on_close = function()
            if SHARED.panel == panel then SHARED.panel = nil end
        end,
    }
    SHARED.panel = panel
    UIManager:show(panel)
end
-- ---------- 面板里各快捷动作 → xread/feature_quick_actions.lua ----------
-- 验收（tests/autotest 的 unit_pageidx flow）要直接调纯函数，挂到类上便于自检
XRead.pageChapterIndex = pageChapterIndex
XRead.chapterTitleAgrees = chapterTitleAgrees
require("xread.feature_quick_actions").install{
    XRead = XRead,
    SHARED = SHARED,
    BG = BG,
    stopBg = stopBg,
    pageChapterIndex = pageChapterIndex,
    chapterTitleAgrees = chapterTitleAgrees,
    fileSize = fileSize,
    disableEndPopup = disableEndPopup,
    restoreEndPopup = restoreEndPopup,
    hotReload = hotReload,
}

-- ---------- 阅读点击分区：上 1/3 上一页、下 1/3 下一页、中间 1/3 调出配置菜单 ----------
-- 翻页分区方案：act -1=上一页 0=呼出工具栏 1=下一页
-- mode key 存设置 page_mode，翻页管理页展示同款描述
local PAGE_MODES = {
    default = { label = _("上下分区 · 点中间呼出工具栏"),
        desc = _("上 1/3 上一页，中 1/3 呼出工具栏，下 1/3 下一页"),
        zones = {
            { x = 0, y = 0, w = 1, h = 1/3, act = -1 },
            { x = 0, y = 1/3, w = 1, h = 1/3, act = 0 },
            { x = 0, y = 2/3, w = 1, h = 1/3, act = 1 },
        } },
    left_right = { label = _("左右分区 · 点中间呼出工具栏"),
        desc = _("左 1/3 上一页，中 1/3 呼出工具栏，右 1/3 下一页"),
        zones = {
            { x = 0, y = 0, w = 1/3, h = 1, act = -1 },
            { x = 1/3, y = 0, w = 1/3, h = 1, act = 0 },
            { x = 2/3, y = 0, w = 1/3, h = 1, act = 1 },
        } },
}

function XRead:currentPageMode()
    local mode = tostring(self:getSetting("page_mode", "default") or "default")
    return PAGE_MODES[mode] and mode or "default"
end

function XRead:setupCenterTap()
    if not Device:isTouchDevice() then return end
    local ui = self.ui
    if not ui or not ui.document or not ui.registerTouchZones then return end
    -- 接管这些默认分区：翻页、顶部菜单、底部配置菜单、状态栏点击（防止切走 footer 模式）
    local overrides = {}
    for _i, id in ipairs({
        "tap_forward", "tap_backward",
        "readermenu_tap", "readermenu_ext_tap",
        "readerconfigmenu_tap", "readerconfigmenu_ext_tap",
        "readerfooter_tap", "xread_center_tap",
    }) do
        if ui:checkRegisterTouchZone(id) then overrides[#overrides + 1] = id end
    end
    -- 按翻页管理选中的方案注册分区（id 不变，重新注册即覆盖旧方案）
    local mode = PAGE_MODES[self:currentPageMode()] or PAGE_MODES.default
    local zone_ids = { "xread_tap_top", "xread_tap_middle", "xread_tap_bottom" }
    for i, z in ipairs(mode.zones) do
        local act = z.act
        ui:registerTouchZones({
            {
                id = zone_ids[i],
                ges = "tap",
                screen_zone = { ratio_x = z.x, ratio_y = z.y, ratio_w = z.w, ratio_h = z.h },
                overrides = overrides,
                handler = function(ges) return self:onReaderTapZone(ges, act) end,
            },
        })
    end
end
-- 只有“从阅读X打开的书”才接管点击分区，普通 TXT/EPUB 不受影响
-- act: -1 上一页 / 0 呼出工具栏 / 1 下一页
function XRead:onReaderTapZone(ges, act)
    local doc = self.ui and self.ui.document
    if not doc or not doc.file then return false end
    -- 只认领阅读X打开的书（正文文件都在 BOOK_DIR 下）；非 xread 书不拦截
    if not SHARED.book or not doc.file:find(BOOK_DIR, 1, true) then return false end
    -- 自愈：跳章/重开等瞬间 txt_path 可能短暂错位，直接认领并修复，
    -- 绝不把点击泄漏给 KOReader 原生菜单/设置面板（表现为正文里弹出双栏/屏幕方向设置）
    if SHARED.txt_path ~= doc.file then
        SHARED.txt_path, SHARED.txt_size = doc.file, fileSize(doc.file)
    end
    if act == 0 then
        self:showQuickPanel()
        return true
    end
    local pager = self.ui.paging or self.ui.rolling
    if pager and pager.onGotoViewRel then
        pager:onGotoViewRel(act)
    end
    -- 无论翻页是否成功都吞掉事件，防止落回原生 readerconfigmenu/readermenu 分区
    return true
end
-- ---------- 设置读写 ----------
-- 日志分流器状态（定义提前到这里：saveSetting 要把新级别同步给它，见下）
local log_tap = {}

function XRead:getSetting(key, default)
    local v = self.settings:readSetting(key)
    if v == nil or v == "" then return default end
    return v
end

function XRead:saveSetting(key, value)
    self.settings:saveSetting(key, value)
    self.settings:flush()
    -- 日志级别的读方是分流器共用的那一份 settings（FM / ReaderUI 各有一个实例，
    -- 各持一份 data）。改完顺手同步过去，否则另一个实例仍然按旧值决定写不写。
    if key == "log_level" or key == "debug_log" then
        local shared = log_tap.settings
        if shared and shared ~= self.settings and shared.data then
            shared.data[key] = value
        end
    end
end

-- ---------- 调试日志（0.6.120；0.6.131 改成三档级别）----------
-- 「测试管理 → 前端日志级别」：调试 / 正常 / 警告，三个都不选 = 关闭。
--   调试 = 警告 + 正常 + 调试（含翻章、目录点击这类流水，最啰嗦）
--   正常 = 警告 + 正常（默认关注的诊断）
--   警告 = 只记失败/降级（日志最小，专治「出事时只想看错误」）
-- 落盘到 <dataDir>/xread_books/xread_debug.log；关闭时 dlog 直接返回，零 IO。
-- 级别只影响「写不写这一行」，不改任何业务行为。
--
-- 0.6.136：插件里 90 多处诊断日志走的是 KOReader 的 logger.*（只 io.write 到启动
-- 终端，任何情况下都不落 xread_debug.log）——用户按「调试」抓日志，文件里只有
-- dlog* 那寥寥几行，其余全在终端里，等于抓不到。这里给全局 logger 装一个分流器：
-- 以 xread / [MiuRead] 开头的行，除照常进控制台外，再按当前级别追加落盘。
-- logger.dbg 在没开 KOReader DEBUG 时是 noop（控制台什么都不打），分流器仍会在
-- 「调试」级别把它写进文件——正是想要的效果。
local LOG_LEVEL_RANK = { debug = 3, normal = 2, warn = 1 }
-- 只接管本插件自己的输出，KOReader 与其它插件的日志一条都不碰
local LOG_TAP_PREFIX = { "xread", "[MiuRead]", "[XRead]" }
-- log_tap 已在「设置读写」前声明（saveSetting 要同步级别）

function XRead:debugLogPath()
    return BOOK_DIR .. "/xread_debug.log"
end

-- 级别的唯一读法：所有实例都看 log_tap.settings 那一份，避免两个 XRead 实例
-- 各自缓存 settings 造成的「一个开了、另一个还以为关着」。
local function log_level_of(settings)
    if not settings then return nil end
    local ok, lv = pcall(function()
        local v = tostring(settings:readSetting("log_level") or "")
        if LOG_LEVEL_RANK[v] then return v end
        -- 向后兼容 0.6.120~0.6.130 的开关：老配置 debug_log=1 视为「正常」
        if tostring(settings:readSetting("debug_log") or "0") == "1" then return "normal" end
        return nil
    end)
    if ok then return lv end
    return nil
end

-- 当前级别："debug" | "normal" | "warn" | nil(关闭)
function XRead:debugLogLevel()
    return log_level_of(log_tap.settings or self.settings)
end

function XRead:debugLogEnabled()
    return self:debugLogLevel() ~= nil
end

-- 追加一行到诊断日志。逐行 open/close（不常驻句柄）：用户 rm 掉文件后能立刻重建，
-- 也不会因为句柄指向已删除的 inode 而「写了看不见」。
local function log_append(text)
    local path = log_tap.path
    if not path then return end
    local f = io.open(path, "a")
    if not f then return end
    pcall(function()
        f:write(text, "\n")
    end)
    f:close()
end

-- 把 logger.info("xread ...", a, b) 拼成一行（logger 自己也是空格拼接）
local function log_join(first, ...)
    local n = select("#", ...)
    if n == 0 then return tostring(first) end
    local parts = { tostring(first) }
    for _i = 1, n do
        local v = select(_i, ...)
        local ok, s = pcall(tostring, v)
        parts[#parts + 1] = ok and s or "?"
    end
    return table.concat(parts, " ")
end

-- 包一层：命中前缀 → 先落盘（按级别过滤），再原样交给原函数打控制台
local function log_tap_make(kind, rank, orig)
    if type(orig) ~= "function" then return orig end
    return function(first, ...)
        if type(first) == "string" then
            for _i = 1, #LOG_TAP_PREFIX do
                local p = LOG_TAP_PREFIX[_i]
                if first:sub(1, #p) == p then
                    local body = log_join(first, ...)
                    pcall(function()
                        local cur = log_level_of(log_tap.settings)
                        if not cur then return end
                        if (LOG_LEVEL_RANK[cur] or 0) < rank then return end
                        log_append(string.format("%s [%s] %s",
                            os.date("[%m-%d %H:%M:%S]"), kind, body))
                    end)
                    break
                end
            end
        end
        return orig(first, ...)
    end
end

-- 在 init 里调一次。装了之后插件所有 logger.* 都会进诊断日志文件。
function XRead:initLogTap()
    log_tap.settings = self.settings
    log_tap.path = self:debugLogPath()
    if log_tap.installed then return end
    log_tap.installed = true
    pcall(function() util.makePath(BOOK_DIR) end)
    log_tap.raw = {
        info = logger.info, warn = logger.warn, err = logger.err, dbg = logger.dbg,
    }
    -- 一次性体积保护：超过 2MB 先挪走再继续写（不做每行 stat，免得拖慢刷新）
    pcall(function()
        local f = io.open(log_tap.path, "r")
        if not f then return end
        local size = f:seek("end")
        f:close()
        if size and size > 2 * 1024 * 1024 then
            os.remove(log_tap.path .. ".1")
            os.rename(log_tap.path, log_tap.path .. ".1")
        end
    end)
    local function apply()
        local raw = log_tap.raw or {}
        logger.info = log_tap_make("info", 2, raw.info)
        logger.warn = log_tap_make("warn", 1, raw.warn)
        logger.err  = log_tap_make("err",  1, raw.err)
        logger.dbg  = log_tap_make("dbg",  3, raw.dbg)
    end
    log_tap.apply = apply
    apply()
    -- 0.6.138：把验收锚点接进诊断日志。119 处 Autotest.log/logf 覆盖了
    -- 开书、目录、正文抓取、后台补章、跳章、跨章、缓存、书架刷新这些流程，
    -- 但它们以前只在 XREAD_AUTOTEST 下 print，用户在「调试」级别抓到的
    -- 日志里一条流程都没有。sink 按「调试」级别落盘（高频流水，正常级别太吵），
    -- 关键里程碑仍由 dlog/dlogw 另行记一条。
    pcall(function()
        local ok_a, A = pcall(require, "xread.autotest")
        if ok_a and A then
            A.sink = function(text)
                if not log_tap.path then return end
                local cur = log_level_of(log_tap.settings)
                if not cur then return end
                if (LOG_LEVEL_RANK[cur] or 0) < LOG_LEVEL_RANK.debug then return end
                log_append(string.format("%s [flow] %s", os.date("[%m-%d %H:%M:%S]"),
                    tostring(text)))
            end
        end
    end)
    -- Logger:setLevel 会把四个函数整体换成 noop / 原函数（换掉分流器）。
    -- 先摘再设再套，既保住分流器，也不破坏 KOReader 自己的级别语义。
    local orig_set_level = logger.setLevel
    if type(orig_set_level) == "function" and not logger._xread_setlevel_hooked then
        logger._xread_setlevel_hooked = true
        logger.setLevel = function(lg, lvl)
            local raw = log_tap.raw or {}
            logger.info, logger.warn = raw.info, raw.warn
            logger.err, logger.dbg = raw.err, raw.dbg
            local r = orig_set_level(lg, lvl)
            -- setLevel 之后才是「当前级别的真函数」，重新抓一份再套分流器
            log_tap.raw = {
                info = logger.info, warn = logger.warn, err = logger.err, dbg = logger.dbg,
            }
            if log_tap.apply then log_tap.apply() end
            return r
        end
    end
end

-- 内部出口：need 是这条日志的最低级别
function XRead:_logWrite(need, tag, fmt, ...)
    local cur = self:debugLogLevel()
    if not cur then return end
    if (LOG_LEVEL_RANK[cur] or 0) < (LOG_LEVEL_RANK[need] or 2) then return end
    local ok, line = pcall(string.format, fmt, ...)
    if not ok then line = tostring(fmt) end
    local text = string.format("%s [%s] %s", os.date("[%m-%d %H:%M:%S]"), tostring(tag), line)
    -- 控制台：用分流器之前的原始出口，否则这一行会被再写一遍文件
    local raw_out = log_tap.raw and log_tap.raw.info
    if type(raw_out) == "function" then pcall(raw_out, "xread diag", text) end
    log_append(text)
end

-- 正常级以上都写（原有调用点语义不变）
function XRead:dlog(tag, fmt, ...) return self:_logWrite("normal", tag, fmt, ...) end
-- 只有「警告」「调试」两个级别写：失败 / 降级 / 兜底
function XRead:dlogw(tag, fmt, ...) return self:_logWrite("warn", tag, fmt, ...) end
-- 只有「调试」级别写：高频流水
function XRead:dlogd(tag, fmt, ...) return self:_logWrite("debug", tag, fmt, ...) end
-- ---------- 设置界面 ----------

-- ---------- 更多面板（首页 ≡ / 设置入口） ----------
-- 通用：标题 + 一列功能行 + 点空白/返回键关闭的全屏浮层
function XRead:showMoreListPanel(title, items, opts)
    Perf.begin("panel_build")
    -- 连点/卡顿排队时会连续调到这里：先把上一个关掉，避免两层完全重叠的面板。
    -- 引用必须放 SHARED：FM 和 ReaderUI 各有一个插件实例（各自一份 self），
    -- 用 self._more_panel_view 时两个实例互相看不见对方弹的面板，叠两层后
    -- 点哪一行都只是关掉最上面那层、露出下面一模一样的一层，看起来「完全没反应」。
    local prev = SHARED.more_panel or self._more_panel_view
    if prev then
        pcall(function() UIManager:close(prev) end)
        -- 连点/卡顿排队时走到这里：把旧面板关掉再开，堆里永远只有一层
        if Autotest.enabled() then Autotest.log("more_panel_reuse") end
    end
    SHARED.more_panel, self._more_panel_view = nil, nil
    local VerticalGroup = require("ui/widget/verticalgroup")
    local HorizontalGroup = require("ui/widget/horizontalgroup")
    local HorizontalSpan = require("ui/widget/horizontalspan")
    local FrameContainer = require("ui/widget/container/framecontainer")
    local CenterContainer = require("ui/widget/container/centercontainer")
    local LeftContainer = require("ui/widget/container/leftcontainer")
    local InputContainer = require("ui/widget/container/inputcontainer")
    local TextBoxWidget = require("ui/widget/textboxwidget")
    local TextWidget = require("ui/widget/textwidget")
    local LineWidget = require("ui/widget/linewidget")
    local GestureRange = require("ui/gesturerange")
    local Font = require("ui/font")
    local Blitbuffer = require("ffi/blitbuffer")
    local Geom = require("ui/geometry")
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local W = math.min(sw - 80, 700)
    local pad = math.floor(sw * 0.03)
    local inner_w = W - pad * 2
    local face_title = Font:getFace("cfont", 22)
    local face_row = Font:getFace("cfont", 18)
    local face_hint = Font:getFace("smallinfofont", 13)
    local dialog  -- forward
    -- 统一关闭路径（✕ / 点空白 / 返回键 / 行点击）：清引用 + full 刷。
    -- 收敛到一处，既避免 four-copy 漂移，也保证 autotest 的 more_panel_reuse 语义。
    -- 0.6.133：新增 defer 形参给「行点击」用 —— 见下面行回调的说明。
    local function dismiss(defer)
        if self._more_panel_view == dialog then self._more_panel_view = nil end
        if SHARED.more_panel == dialog then SHARED.more_panel = nil end
        if defer then
            Repaint.close(dialog, "defer")
        else
            Repaint.close(dialog)   -- 0.6.132：关闭即整屏 full，无 partial 过渡帧
        end
    end
    local MoreRow = InputContainer:extend{
        text = nil, width = nil, height = nil, callback = nil,
    }

    function MoreRow:init()
        local hpad = Screen:scaleBySize(14)
        local tw = TextWidget:new{
            text = self.text,
            face = face_row,
            fgcolor = Blitbuffer.COLOR_BLACK,
            max_width = self.width - hpad * 2,
        }
        self.frame = FrameContainer:new{
            bordersize = 1, color = Blitbuffer.COLOR_GRAY_D,
            background = Blitbuffer.COLOR_WHITE,
            padding = 0, margin = 0,
            padding_left = hpad, padding_right = hpad,
            width = self.width, height = self.height,
            LeftContainer:new{
                dimen = Geom:new{ w = self.width - 2 * hpad, h = self.height }, tw,
            },
        }
        self[1] = self.frame
        self.text_widget = tw   -- 供异步结果就地改文字（如后端版本）
        self.dimen = Geom:new{ w = self.width, h = self.height }
        self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = self.dimen } } }
    end

    function MoreRow:onTap()
        if self.callback then self.callback() end
        return true
    end

    -- 自动验收：打印每行的屏幕中心坐标，用例按「文字 → 坐标」点击。
    -- 原来 15c/29 是硬编码 y（495/596/…/1000），一加菜单项就全部点偏，
    -- 只能靠人去数行数改坐标。这里让面板自己报位置，增删条目不用再动用例。
    function MoreRow:paintTo(bb, x, y)
        if not self._pos_logged and Autotest.enabled() then
            self._pos_logged = true
            Autotest.logf("more_row text=%s x=%d y=%d w=%d h=%d",
                tostring(self.text or ""),
                math.floor(x + self.width / 2), math.floor(y + self.height / 2),
                self.width, self.height)
        end
        return InputContainer.paintTo(self, bb, x, y)
    end
    local row_h = Screen:scaleBySize(56)
    local gap = Screen:scaleBySize(12)
    local rows = VerticalGroup:new{ align = "left" }
    local rows_map = {}
    for idx, item in ipairs(items) do
        local row = MoreRow:new{
            text = item.label,
            width = inner_w, height = row_h,
            callback = function()
                -- callback 为空的行是纯信息展示（如版本号），点击无动作
                if item.callback then
                    -- dismiss 统一做「关面板 + 清引用 + 整屏重绘」：这个面板是整屏的
                    -- （居中卡片 + 压暗遮罩），不整屏重绘底下会留旧卡片/底图残影
                    -- （「系统管理」打开 KOReader 菜单时最明显）。
                    -- 0.6.133：这里用 defer —— 关闭本身不刷屏，把这一次整屏 full 让给
                    -- 下一 tick 打开的新界面（Modal.show / MessageBox / KOReader 菜单都会
                    -- 调 Repaint.commit）。0.6.132 是「关一次 full + 开一次 full」，
                    -- 实测间隔 52ms，真机上连闪两下；改成 defer 后只闪一次。
                    -- 若该行动作压根不刷屏（纯后台任务），0.25s 后 watchdog 自己解冻，
                    -- 仍然是 1 次 full，只是晚一点点 —— 不会出现「面板关不掉」。
                    dismiss("defer")
                    -- 动作挪到下一 tick：同一帧里「关面板 + 开菜单」在卡顿（事件排队）
                    -- 时会被这次整屏重绘盖掉，屏幕上看不出任何变化（用户报的
                    -- 「点系统管理没反应」）。分开两个 tick，菜单一定画在面板之后。
                    local act = item.callback
                    if Autotest.enabled() then
                        Autotest.logf("more_row_tap tag=%s", tostring(item.key or item.label or ""))
                    end
                    UIManager:nextTick(function()
                        local ok, err = pcall(act)
                        if not ok then
                            logger.warn("xread more_row action failed:", err)
                        end
                    end)
                end
                return true
            end,
        }
        rows[#rows + 1] = row
        if item.key then rows_map[item.key] = row end
        if idx < #items then
            rows[#rows + 1] = HorizontalSpan:new{ width = gap }
        end
    end
    local card = VerticalGroup:new{ align = "left" }
    -- 标题行右侧统一放「✕」关闭按钮（右上角），与账号/地址/书籍设置面板一致
    local title_tw = TextWidget:new{
        text = title, face = face_title, bold = true,
        fgcolor = Blitbuffer.COLOR_BLACK,
    }
    local close_w = UICommon.closeButtonSize()
    local title_stretch = inner_w - title_tw:getSize().w - close_w
    if title_stretch < 0 then title_stretch = 0 end
    card[#card + 1] = HorizontalGroup:new{ align = "center",
        title_tw, HorizontalSpan:new{ width = title_stretch },
        UICommon.closeButtonAtEdge(dismiss, pad, close_w) }
    card[#card + 1] = HorizontalSpan:new{ width = Screen:scaleBySize(14) }
    card[#card + 1] = LineWidget:new{
        dimen = Geom:new{ w = inner_w, h = 1 },
        background = Blitbuffer.COLOR_GRAY_D,
    }
    card[#card + 1] = HorizontalSpan:new{ width = Screen:scaleBySize(14) }
    card[#card + 1] = rows
    if opts and opts.hint then
        card[#card + 1] = HorizontalSpan:new{ width = Screen:scaleBySize(14) }
        card[#card + 1] = TextBoxWidget:new{
            text = opts.hint, face = face_hint,
            width = inner_w, fgcolor = Blitbuffer.COLOR_GRAY,
        }
    end
    local frame = FrameContainer:new{
        bordersize = 2, color = Blitbuffer.COLOR_BLACK,
        background = Blitbuffer.COLOR_WHITE, radius = 8,
        padding = pad, margin = 0,
        card,
    }
    -- 点空白或按返回键直接关闭（无草稿要保存）。外壳统一走 Modal 工厂：
    -- 单实例互斥 + show 前整屏基线刷（修正文重影）+ 半透明遮罩，都在工厂里。
    local Modal = require("xread.miui.modal")
    dialog = Modal.show{
        frame = frame,
        on_close = dismiss,
    }
    dialog._owner = self
    self._more_panel_view = dialog
    SHARED.more_panel = dialog
    Perf.finish("panel_build", "rows=" .. tostring(#items))
    if opts and type(opts.on_rows_built) == "function" then
        pcall(opts.on_rows_built, rows_map)
    end
end

-- ---------- 设置 / 更多 / 升级 → xread/feature_menus.lua ----------
-- 每个 feature 模块只声明自己真正需要的依赖：通用模块自己 require，
-- main.lua 的私有小工具从这里显式传入（不复制实现，也不依赖全局）。
require("xread.feature_menus").install{
    XRead = XRead,
    SHARED = SHARED,
    PAGE_MODES = PAGE_MODES,
    now_ms = now_ms,
    readable_error = readable_error,
    display_address = display_address,
}

-- ---------- 书内设置 / 排版 / 同步 → xread/feature_book_settings.lua ----------
--- 0.6.148（D2）：撤销「这本书是漫画」的结论（误判逃生门）。
-- 只删标记 + 清掉该书可能残留的「[图 N]」文本分片，正文下次打开走网络。
function XRead:clearComicMark(book)
    book = book or SHARED.book
    if type(book) ~= "table" then return false end
    pcall(os.remove, comicMarkPath(book))
    if SHARED.book then
        local a = tostring(SHARED.book.bookUrl or SHARED.book.name)
        local b = tostring(book.bookUrl or book.name)
        if a == b then SHARED.is_comic = false end
    end
    pcall(function() self.chapter_cache:remove(book) end)
    pcall(function() self:dlog("comic_mark", "cleared book=%s", tostring(book.name)) end)
    return true
end

require("xread.feature_book_settings").install{
    XRead = XRead,
    SHARED = SHARED,
    chapterHtmlHead = chapterHtmlHead,
    chapterBlock = chapterBlock,
    fileSize = fileSize,
    hotReload = hotReload,
    isComicBook = isComicBook,
}

-- ---------- 移除书籍 / 整本预缓存 / 漫画 → xread/feature_book_cache.lua ----------
require("xread.feature_book_cache").install{
    XRead = XRead,
    SHARED = SHARED,
    BOOK_DIR = BOOK_DIR,
    bookCacheStem = bookCacheStem,
    removeBookCacheFiles = removeBookCacheFiles,
    fileSize = fileSize,
    readable_error = readable_error,
    readable_error_parts = readable_error_parts,
    reapSubProcess = reapSubProcess,
    writeComicMark = writeComicMark,
    isComicBook = isComicBook,
    comicMarkPath = comicMarkPath,
}

return XRead
