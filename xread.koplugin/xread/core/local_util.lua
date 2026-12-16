-- xread/core/local_util.lua
-- 0.6.216：从 main.lua 抽出的无状态/低状态工具集（路径、正文拼装、TOC 定位、
-- 漫画判定、热重载、错误文案与时间源）。这些函数原本是 main.lua 的文件内 local，
-- 被 main 与多个 feature 共享；抽到独立模块后，main.lua 只保留组合与生命周期。
local Err = require("xread.core.err")
local UIManager = require("ui/uimanager")
local Device = require("device")
local Event = require("ui/event")
local Autotest = require("xread.core.autotest")
local XUtil = require("xread.core.util")
-- 0.6.266：core 层不再在加载期静态依赖 feature 层。ChapterCache / ComicLayout
-- 都是「用到才需要」的叶子，改成调用点 require（首次 require 后由 package.loaded
-- 兜住，热路径上只有一次表查找），core -> feature 的加载期边从此不存在。
local function chapterCache() return require("xread.cache.chapter_cache") end
local function comicLayout() return require("xread.reader.comic_layout") end
local logger = require("logger")
local ffiutil = require("ffi/util")
local util = require("util")
local lfs = require("libs/libkoreader-lfs")
local _ = require("gettext")
local Timer = require("xread.core.timer")
-- 0.6.262：core 层不在加载期硬依赖 miui 层。Repaint 只在热重载收尾两处用到，
-- 改成用到时再 require，core -> miui 的加载期依赖就断掉了（运行时才连）。
local function repaint() return require("xread.xreadui.repaint") end

local Paths = require("xread.core.paths")

local M = {}
local SHARED, BOOK_DIR
local zhText
local safeFileName = XUtil.safeFileName

local function reapSubProcess(pid, kill_first)
    if not pid then return end
    if kill_first then Err.safe("misc", "main.subproc.kill", nil, ffiutil.terminateSubProcess, pid) end
    for _ = 1, 40 do
        if ffiutil.isSubProcessDone(pid) then return end
        ffiutil.sleep(0.05)
    end
    Err.safe("misc", "main.subproc.kill2", nil, ffiutil.terminateSubProcess, pid)
    ffiutil.isSubProcessDone(pid)
end
--- 非阻塞回收子进程：每 0.5s 用 waitpid(WNOHANG) 看一次，10s 还没结束就 kill。
-- 不能直接用 reapSubProcess：它内部 sleep 轮询（最多 2s），在退出书籍这种路径上
-- 等于又把 UI 冻 2 秒 —— 和要解决的问题同构。
local function reapSubProcessAsync(pid, tries)
    if not (pid and ffiutil and ffiutil.isSubProcessDone) then return end
    tries = (tries or 0) + 1
    local ok, done = Err.safe("misc", "main.subproc.done", nil, ffiutil.isSubProcessDone, pid)
    if ok and done then return end
    if tries > 20 then
        Err.safe("misc", "main.subproc.kill3", nil, ffiutil.terminateSubProcess, pid)
        return
    end
    Timer.fire("reap", 0.5, function() reapSubProcessAsync(pid, tries) end)
end
local function display_address(addr)
    local f = require("xread.net.backend").display_address
    if f then return f(addr) end
    return tostring(addr or "")
end
--- 插件版本：唯一来源是插件根目录的 _meta.lua
-- 原来这里硬编码 "0.6.10"，升级到 0.6.13 后关于页/更新提示仍显示旧版本，
-- 两个版本号迟早会再次对不上，所以直接读 _meta.lua。
local function readPluginVersion()
    local src = debug.getinfo(1, "S").source or ""
    if src:sub(1, 1) == "@" then src = src:sub(2) end
    -- 本模块位于 <plugin>/xread/core/，插件根目录要再上两级。
    local root = src:match("^(.*)[/\\]xread[/\\]core[/\\]") or ""
    if root ~= "" then root = root .. "/" end
    local ok, meta = Err.safe("misc", "main.meta.load", nil, dofile, root .. "_meta.lua")
    if ok and type(meta) == "table" and meta.version then
        return tostring(meta.version)
    end
    return "0.0.0"
end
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
    -- 0.6.173：不再按 raw 表身份缓存。换章/重排后 KOReader 会原地改写同一张
    -- toc 表（条目还在、page 已经变了），缓存会把旧页码一直带下去，
    -- 表现就是「目录点第 151 章落到第 150 章」。每次重建只有几十条，开销可忽略。
    local list = {}
    for i = 1, #raw do
        local e = raw[i]
        local t = e and e.title
        if type(t) == "string" and t:gsub("%s", "") ~= "" then
            list[#list + 1] = e
        end
    end
    return list, raw
end
--- 当前页所属的原生 TOC 标题（就是 h2 的原文）。拿不到返回 nil。
local function tocTitleAtPage(ui, pageno)
    if not (ui and ui.toc) then return nil end
    local p = tonumber(pageno) or 1
    local ok, t = Err.safe("misc", "main.toc.title", nil, function() return ui.toc:getTocTitleByPage(p) end)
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
    local ok, conv = Err.safe("misc", "main.zh.convert", nil, zhText, tostring(raw))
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
--- 0.6.176：用「文档 TOC 首条标题」在全书章节表里定位当前文档的起始章。
--- 页脚唯一可信的是「屏幕上的这份文档」：SHARED.doc_first 只描述插件最后写出的文件，
--- switchDocument 失败/迟到时两者错位（真机日志：正文所在文档 11 章 66 页、
--- 记账 first=477 last=477），整段页码→章节换算就全错了。
--- 命中即返回全书章号；找不到返回 nil（调用方回落原有推算）。
local function docFirstFromToc(ui, chapters)
    local toc = xreadTocEntries(ui)
    if not toc or #toc == 0 then return nil end
    if type(chapters) ~= "table" or #chapters == 0 then return nil end
    local want = normTitle(toc[1] and toc[1].title)
    if want == "" then return nil end
    local hits = {}
    for i = 1, #chapters do
        local ch = chapters[i]
        local raw = type(ch) == "table" and (ch.title or ch.name) or nil
        if raw and titleEq(raw, want) then hits[#hits + 1] = i end
    end
    if #hits == 1 then return hits[1] end
    if #hits == 0 then return nil end
    -- 同名章（卷节点/重名标题）：取离「当前记账位置」最近的那个
    local near = tonumber(SHARED.index) or tonumber(SHARED.doc_first) or hits[1]
    local best, bd
    for _, i in ipairs(hits) do
        local d = math.abs(i - near)
        if not best or d < bd then best, bd = i, d end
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
        local hit = comicLayout().at(cl, pageno)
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
    -- 0.6.176：先验「这份记账是不是屏上这份文档的」。
    -- ① 文件路径不符（switchDocument 未生效，屏上还是旧文档）；
    -- ② 记账 1 章，文档 TOC 却有 11 条（文件实际拼了 11 章）。
    -- 任一成立就把 doc_first/doc_last 当无效，改用 TOC 首条标题定位起始章，
    -- 否则每页都会被算成 doc_first 那一章（真机：正文 488、页尾 486 永不更新）。
    local doc_file = ui and ui.document and ui.document.file
    if doc_file and SHARED.doc_path and doc_file ~= SHARED.doc_path then
        first, doc_count = 1, 0
    end
    if doc_count > 0 and has_toc and #toc > doc_count + 1 then
        first, doc_count = 1, 0
    end
    if doc_count <= 0 and has_toc and total > 0 then
        local f = docFirstFromToc(ui, chapters)
        if f then
            first, doc_count = f, #toc
        end
    end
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
        -- 0.6.169：TOC 条目少于文档章数时，不能把 span 夹到 #toc。
        -- 真实现场：文档拼了 2 章（doc_count=2），但原生 TOC 只解析出 1 条；
        -- 旧逻辑 span=min(2,1)=1，翻到第 2 章那一页仍算成第 1 章，页脚/页面标题
        -- 与正文 h2 对不上。条目少时改用页码比例映射，条目多时仍夹到 doc_count。
        local use_toc = has_toc and #toc >= doc_count
        if use_toc and toc_idx > span then toc_idx = span end
        local guess
        if use_toc then
            -- TOC 条目 = 文档里的 h2 = 一章一个，直接按条目序号换算
            guess = first + toc_idx - 1
        else
            -- 完全没有 TOC：只能按当前页在本文件里的相对位置换算
            local pages = 1
            local ok_pages, page_val = Err.safe("misc", "main.page.pages", nil, function()
                local footer = ui and ui.view and ui.view.footer
                return tonumber(footer and footer.pages) or 1
            end)
            if ok_pages then pages = tonumber(page_val) or 1 end
            local pos = math.max(0, math.min(1, (pageno - 1) / math.max(1, pages)))
            guess = first + math.floor(pos * span)
        end
        -- 0.6.137：h2 就是章节标题，所以用「当前页的 TOC 标题」在文档章范围内
        -- 反查同名章。命中即为精确值（同名章取离 guess 最近的），
        -- 与 TOC 的页码新不新鲜、条目数对不对都无关 —— 这一步兜住了上面两种推算。
        -- TOC 不完整时（条目少于文档章数）不能用「最近 TOC 标题」反查，
        -- 否则第 2 章那一页会被第 1 章的标题吸回去；此时只用页码比例。
        local by_title = use_toc and chapterByTocTitle(ui, pageno, chapters, first, span, guess) or nil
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
-- 简繁转换模式：拼正文（textToHtmlParas / chapterBlock）时按它转字。
-- 放在模块级是因为拼正文的函数是文件内 local，拿不到 self。
-- 模块**懒加载**：zh_convert.lua 有 47KB 字表，只有真的切到「简体/繁体」时才 require，
-- 绝大多数用户全程用不到，不需要在开机时把它读进来占内存。
local ZhConvert

zhText = function(s)
    local mode = SHARED.zh_mode
    if mode == "s" or mode == "t" then
        if not ZhConvert then
            local ok_req, mod = Err.safe("misc", "main.zh.load", nil, require, "xread.core.zh_convert")
            ZhConvert = ok_req and mod or nil
        end
        if ZhConvert then
            local ok, out = Err.safe("misc", "main.zh.convert2", nil, ZhConvert.convert, tostring(s or ""), mode)
            if ok and out then return out end
        end
    end
    return s
end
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
        .. 'h2 { page-break-before: always; font-weight: bold; font-size: 1.2em; margin-top: 0.2em; margin-bottom: 0.6em; }'
        .. 'p { text-indent: 2em; margin: 0; }'
        .. '</style></head><body>'
end
-- 正文纯文本 -> <p> 段落：折叠所有空白行，杜绝大片空白
-- 0.6.161（D33）：简繁转换从「每行一次」改成「整章一次」。
-- 旧写法对每一行调 zhText（内含 pcall + 逐字查表），一章 500~1000 行就是上千次
-- pcall/闭包开销；整章先转一次再切行，语义完全一致（转换只做字符映射，不动换行），
--- 少掉的是每行的函数调用与 pcall。超长章节（>100KB）收益最明显。
local function textToHtmlParas(text)
    local body = tostring(text or "")
    if SHARED.zh_mode == "s" or SHARED.zh_mode == "t" then body = zhText(body) end
    local out = {}
    for line in body:gmatch("[^\n]+") do
        line = line:gsub("^%s+", ""):gsub("%s+$", "")
        if line ~= "" then out[#out + 1] = "<p>" .. htmlEscape(line) .. "</p>" end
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

--- 0.6.165（P-07）：只保留「当前批 ±1」的批次 HTML，其余连 sidecar 一起删。
--- 旧实现每跨一批就新建一个 <stem>_<index>.html，从不回收；一本 432 章按每批
--- 3 章外推约 19MB，且每个文件还会生成 sidecar。保留 ±1 是为了：
---   · 上一批：用户往回翻时仍能秒开；
---   · 下一批：刚生成、可能正在被 hotReload/预取引用。
--- 只匹配本书 stem，绝不碰其他书的文件。
local function cleanupOldBatches(book, keep_index)
    local stem = bookCacheStem(book)
    local lo = math.max(1, (tonumber(keep_index) or 1) - 1)
    local hi = (tonumber(keep_index) or 1) + 1
    local removed, freed = 0, 0
    local ok, iter, dir_obj = Err.safe("misc", "main.dir.scan", nil, lfs.dir, BOOK_DIR)
    if not ok or not iter then return 0, 0 end
    for name in iter, dir_obj do
        local idx = tonumber(tostring(name):match("^" .. stem .. "_(%d+)%.html$"))
        if idx and (idx < lo or idx > hi) then
            local p = BOOK_DIR .. "/" .. name
            local sz = tonumber(lfs.attributes(p, "size")) or 0
            Err.safe("misc", "main.file.remove", nil, os.remove, p)
            chapterCache().purgeDir(p .. ".sdr")
            freed = freed + sz
            removed = removed + 1
        end
    end
    return removed, freed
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
    local ok, iter, obj = Err.safe("misc", "main.dir.scan2", nil, lfs.dir, BOOK_DIR)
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
                        Err.safe("misc", "main.file.rename", nil, os.rename, BOOK_DIR .. "/" .. fname, target)
                    end
                    -- 0.6.186（R11）：漫画包的边车（<包>.man 清单、<包>.done 完成标记）
                    -- 必须跟着包一起改名，否则包在、标记不在 → 被判「没下全」整包重下。
                    for _, ext in ipairs({ ".man", ".done" }) do
                        local side_src = BOOK_DIR .. "/" .. fname .. ext
                        local side_dst = target .. ext
                        if lfs.attributes(side_src, "mode") == "file"
                            and lfs.attributes(side_dst, "mode") == nil then
                            Err.safe("misc", "main.file.rename2", nil, os.rename, side_src, side_dst)
                        end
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
    local ok, iter, obj = Err.safe("misc", "main.dir.scan3", nil, lfs.dir, BOOK_DIR)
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
    for _, f in ipairs(targets) do Err.safe("misc", "main.file.remove2", nil, os.remove, f) end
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
    Err.safe("misc", "main.comic.mark.write", nil, function()
        util.makePath(BOOK_DIR)
        local path = comicMarkPath(book)
        local hash = tostring(XUtil.hash(tostring(book.bookUrl or book.name or "")))
        -- 0.7.27：同一本书标记已存在且指纹相同就不再覆写，省一次闪存写。
        local old_f = io.open(path, "r")
        if old_f then
            local old = old_f:read("*a") or ""
            old_f:close()
            if old:match("book=([%w]+)") == hash then return end
        end
        local f = io.open(path, "w")
        if f then
            f:write(string.format("book=%s\nsrc=%s\nt=%d\n",
                hash, tostring(hint or "unknown"), os.time()))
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

--- 漫画判定的唯一布尔出口（0.7.0）。
-- 原来目录、开书、预取、首页 hero 四处各写一遍，三种写法：
--   `isComicBook(book) and true or false`（直接调，出错就抛）
--   `guard(function() comic = isComicBook(book) and true or false end)`（吞错但不留痕）
--   `isComicBook and isComicBook(book) or false`（依赖没注入就静默 false）
-- 同一本书在三条路径上偶尔给出不同结论（目录说小说、开书说漫画），排查很难。
-- 收敛到这里：只回 true/false，异常按「不是漫画」处理，但会留一条 E 号可回查。
local function isComic(book)
    local ok, v = Err.safe("misc", "main.comic.detect", nil,
        function() return isComicBook(book) end)
    return (ok and v) and true or false
end

local function fileSize(path)
    if not path then return 0 end
    local ok, size = Err.safe("misc", "main.file.size", nil, function() return lfs.attributes(path, "size") end)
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
    Err.safe("misc", "main.repaint.drop_pending", nil, function()
        UIManager._dirty = {}
        UIManager._refresh_func_stack = {}
    end)
end
-- 热加载同一个文件（追加了新章节后用），要避免把它当成“退出书籍”而中断后台缓存
-- 0.6.193：新增 on_ok 回调（新文档 ReaderReady 后触发）并返回 pcall 结果。
-- 末章 reload 的调用方靠 on_ok 判断「到底成功没有」，失败时回滚 doc_last/txt_size。
local function hotReload(ui, path, on_ok)
    if not ui or not ui.document or ui.document.file ~= path then return false end
    SHARED.reloading = true
    -- 0.6.172 关键修复：后台追加章节后 reloadDocument 会把阅读位置重置到第 1 页，
    -- 真机表现是「正读到第 62 章，底栏突然变回第 58 章 1/131」（正文/页尾错位）。
    -- 记录 reload 前的页码，重载完成后 GotoPage 回去，再强制重算页脚。
    local resume_page = 1
    local ok_page, page_val = Err.safe("misc", "main.reload.page", nil, function()
        return tonumber(ui.document:getCurrentPage()) or 1
    end)
    if ok_page then resume_page = tonumber(page_val) or 1 end
    -- 加载期间屏蔽触摸，避免连点把这一下算到新文档上。
    -- 0.6.165（Batch2）：1.0s → 0.4s。热重载实测 0.3~0.8s，1s 会让跨批后
    -- 第一下翻页稳定被吞；0.4s 覆盖绝大多数 ready 前窗口，又不会让点击「失灵」。
    if Device.input and Device.input.inhibitInputUntil then
        Device.input:inhibitInputUntil(0.4)
    end
    local ok, err = Err.safe("misc", "main.reload", nil, function()
        -- after_close_callback 在旧文档关掉、新文档加载前执行：在这里清重绘
        ui:reloadDocument(function() drop_pending_repaint() end, true, function()
            -- after_open_callback：新文档已 ReaderReady，这时补回阅读位置
            if type(on_ok) == "function" then Err.safe("misc", "main.reload.on_ok", nil, on_ok) end
            UIManager:nextTick(function()
                if resume_page > 1 then
                    Err.safe("misc", "main.reload.goto_page", nil, ui.handleEvent, ui, Event:new("GotoPage", resume_page))
                end
                Err.safe("misc", "main.reload.footer", nil, function()
                    local footer = ui.view and ui.view.footer
                    if footer and footer.updateFooterText then
                        footer:updateFooterText(true)
                        repaint().setDirty(footer, "ui")
                    end
                end)
                if Autotest.enabled() then
                    Autotest.logf("hot_reload_resume page=%s", tostring(resume_page))
                end
            end)
        end)
    end)
    SHARED.reloading = false
    if not ok then
        logger.warn("xread hot reload failed:", tostring(err))
        -- 失败兜底：保证最终能刷回来，不要停在旧画面
        Timer.after("local_util.reload_recover", 0.2, function()
            if UIManager._exit_code == nil then repaint().setDirty("all", "full") end
        end)
    end
    return ok == true
end
local function highres_time()
    local ok, socket = Err.safe("misc", "main.time.socket", nil, require, "socket")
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


-- ---------- 菜单排序：把「阅读X」挪到菜单最前 ----------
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
                    -- 没有参照项（after_key 为空或不存在）：放到这一页最前面
                    local item = table.remove(tab, key_pos)
                    table.insert(tab, 1, item)
                end
                return true
            end
        end
    end
    return false
end

function M.init(env)
    SHARED = env.SHARED
    -- 0.6.253：路径统一走 core/paths 单例（main 在 init 之前已 Paths.set）
    BOOK_DIR = Paths.bookDir()
end

--- 0.6.236：屏上文档真正含的章节区间（TOC 首条标题反查起始章 + 末条标题反查末章）。
--- 本地 TXT 一次拼多章；doc_first/doc_last 只记起点时，末章续章会从「已在本文件里的
--- 下一章」重开一份 html，用户看到的就是读过的章节又出现一遍。
local function docSpanFromToc(ui, chapters)
    local toc = xreadTocEntries(ui)
    if type(toc) ~= "table" or #toc == 0 or type(chapters) ~= "table" or #chapters == 0 then return nil end
    local first = docFirstFromToc(ui, chapters)
    if not first then return nil end
    local last = math.min(#chapters, first + #toc - 1)
    local want = normTitle(toc[#toc] and toc[#toc].title)
    if want ~= "" then
        for j = first, math.min(#chapters, first + #toc + 3) do
            local ch = chapters[j]
            if ch and titleEq(ch.title or ch.name, want) then last = j break end
        end
    end
    if last < first then last = first end
    return first, last
end

M.reapSubProcess = reapSubProcess
M.docSpanFromToc = docSpanFromToc
M.reapSubProcessAsync = reapSubProcessAsync
M.display_address = display_address
M.readPluginVersion = readPluginVersion
M.pageChapterIndex = pageChapterIndex
M.chapterTitleAgrees = chapterTitleAgrees
M.xreadTocEntries = xreadTocEntries
M.looksLikeComic = looksLikeComic
M.chapterHtmlHead = chapterHtmlHead
M.chapterBlock = chapterBlock
M.bookCacheStem = bookCacheStem
M.cleanupOldBatches = cleanupOldBatches
M.migrateLegacyBookFiles = migrateLegacyBookFiles
M.removeBookCacheFiles = removeBookCacheFiles
M.comicMarkPath = comicMarkPath
M.writeComicMark = writeComicMark
M.isComicBook = isComicBook
M.isComic = isComic
M.fileSize = fileSize
M.disableEndPopup = disableEndPopup
M.restoreEndPopup = restoreEndPopup
M.hotReload = hotReload
M.autotest_now = autotest_now
M.now_ms = now_ms
M.readable_error = readable_error
M.readable_error_parts = readable_error_parts
M.moveItemAfter = moveItemAfter

-- 0.6.267（#7）：页尾章节名要复用正文同一套转换，这里把局部函数暴露出去。
M.zhText = zhText

return M
