-- xread/session/open_chapter.lua
-- 0.6.287（287-E）：开书/换章主链（从 main 搬出）。
-- 搬移原则与 285/286 一致：函数体一字不改；main 的文件级局部改为本模块自己的
-- require 与模块级前向声明；装配走 plugin_host 的 FEATURE_SPECS，只吃 XRead 一个 token。

local D = require("xread.session.deps")
local Err = D.Err
local Safe = Err.scope("session.open_chapter")
local guard = Safe.safe
local Autotest, Plog, Perf, UIManager, _, T = D.Autotest, D.Plog, D.Perf, D.UIManager, D._, D.T
local ffiutil, lfs, XUtil, Paths, ComicPlate, MiuiUtil = D.ffiutil, D.lfs, D.XUtil, D.Paths, D.ComicPlate, D.MiuiUtil
local ProgressToast, SHARED, BG, pageChapterIndex, looksLikeComic, chapterHtmlHead = D.ProgressToast, D.SHARED, D.BG, D.pageChapterIndex, D.looksLikeComic, D.chapterHtmlHead
local chapterBlock, bookCacheStem, cleanupOldBatches, migrateLegacyBookFiles, writeComicMark, isComic = D.chapterBlock, D.bookCacheStem, D.cleanupOldBatches, D.migrateLegacyBookFiles, D.writeComicMark, D.isComic
local fileSize, hotReload, autotest_now = D.fileSize, D.hotReload, D.autotest_now
local wallClock = D.wallClock
local Timer = require("xread.core.timer")


local Trace = require("xread.core.trace")
local M = { start = nil }

function M.setup(env)
    local XRead = env.XRead
    local BOOK_DIR = Paths.bookDir()
    -- 后台静默缓存的启动实现在 bg_cache 里，经 bg_state 注册；这里只做转发，
    -- 保持正文 startBg{...} 的写法不变（与 286-C 的 stop_impl 同一套路）。
    local function startBg(job)
        local fn = BG.start_impl
        if fn then return fn(job) end
    end

function XRead:_beginChapterSwitch(book, chapters, index)
    local token = {}
    self._chapter_switch_token = token
    local key = "chapter_switch"
    local title = type(chapters) == "table" and chapters[index] and chapters[index].title or nil
    local title_text = title and tostring(title) or ""
    local is_comic = isComic(book)
    -- 0.6.267（问题归档 #3）：漫画开书/换话一律只留整屏加载牌（白屏「正在加载 第N话」），
    -- 不再弹「切换章节 / 知道了」进度卡——那张卡要手动点掉，直接打断阅读。
    -- 加载牌在 downloadComicAndOpen 里按「需要下载」时挂出，收牌在 after_open（新文档已画好）。
    if is_comic then
        if Autotest.enabled() then
            Autotest.logf("chapter_switch_key=%s comic_skip_toast=1", tostring(index))
        end
        return function() end
    end
    local toast_book_key = tostring((book and (book.bookUrl or book.name)) or "")
    local toast_state_key = toast_book_key .. "#" .. tostring(index)
    -- 0.6.229：漫画本地包通常 100~500ms 就打开，0.15s 就开始弹「切换章节」，
    -- 用户连续翻页时会一话弹一次（还带「知道了」要手动点）。漫画延到 1.2s：
    -- 本话打开完就 finish，卡片根本不会出现；只有真的慢（下载/弱网）才提示，
    -- 且同一本书同一话整个会话只提示一次。
    local toast_delay = is_comic and 1.2 or 0.15
    -- 漫画标题本身就是「第9话」；再拼「第 9 章 · 」会变成「第9章 · 第9话」。
    -- 标题已经以「第…话/章/回/节/卷」开头时也只保留标题，小说同名标题同样适用。
    local title_has_number = title_text:match("^第[0-9一二三四五六七八九十百千万零〇两]+[话章节回卷]") ~= nil
    local function switch_message()
        if is_comic then
            if title_text ~= "" then
                return T(_("正在加载 %1"), title_text)
            end
            return T(_("正在加载第 %1 话"), tostring(index))
        end
        if title_has_number then
            return T(_("正在加载 %1"), title_text)
        end
        local msg = T(_("正在加载第 %1 章"), tostring(index))
        if title_text ~= "" then
            msg = msg .. " · " .. title_text
        end
        return msg
    end
    local function finish()
        if self._chapter_switch_token ~= token then return end
        self._chapter_switch_token = nil
        ProgressToast.close_if(key)
        if Autotest.enabled() then Autotest.log("chapter_switch_finish") end
    end
    Timer.after(Timer.key_for(self, "open_chapter.switch_toast"), toast_delay, function()
        if self._chapter_switch_token ~= token then return end
        if ComicPlate.is_active() then return end   -- 0.6.233：加载牌在时不叠小卡
        if is_comic then
            local seen = SHARED._chapter_switch_seen
            if seen and seen[toast_state_key] then
                if Autotest.enabled() then
                    Autotest.logf("chapter_switch_text_skip key=%s", toast_state_key)
                end
                return
            end
            seen = seen or {}
            SHARED._chapter_switch_seen = seen
            seen[toast_state_key] = true
        end
        local msg = switch_message()
        ProgressToast.show(msg, {
            title = _("切换章节"),
            activity = _("加载中"),
            -- 0.6.224：切章是核心同步加载，不设中止按钮；底部统一只留「知道了」。
            -- 点击只收起卡片，切章继续静默执行，不打断加载。
            ack = true,
            key = key,
        })
        Plog.dlogd("chapter_switch", "progress index=%s", tostring(index))
        if Autotest.enabled() then
            Autotest.logf("chapter_switch_text=%s", msg)
            Autotest.log("chapter_switch_progress=1")
        end
    end)
    -- 兜底：新文档一直没就绪/异常路径没走到 after_open，也不能让卡片常驻。
    Timer.after(Timer.key_for(self, "open_chapter.switch_timeout"), 12, function()
        if self._chapter_switch_token == token then
            Plog.dlogw("chapter_switch", "progress timeout index=%s", tostring(index))
            finish()
        end
    end)
    return finish
end

function XRead:openAtChapter(book, chapters, index, after_open, land)
    -- 0.6.170（重入）：同一本书同一章短时间内只开一次。
    -- 首页/书架双击、目录双击会重复走到这里，两次 switchDocument 会抢同一个 ReaderUI。
    -- 0.6.186（O5）：窗口 1.5s → 0.6s。0.6.170 的 1.5s 会把「看完一章再点回上一章」
    -- 这类合法快速操作一并吞掉（用户点了没反应）；0.6s 仍能拦住真实双击。
    local _open_key = tostring((book and (book.bookUrl or book.name)) or "") .. "#" .. tostring(index)
    local _open_now = wallClock()
    if self._open_chapter_key == _open_key
        and (_open_now - (self._open_chapter_at or 0)) < 0.6 then
        Plog.dlog("open_book", "dedupe chapter key=%s", _open_key)
        -- 0.7.20（P2）：早退也要收口。0.6.170 起这条去重 return 排在 Perf.finish 之前，
        -- 双击时 open_book 的 begin 永远不闭合，诊断日志里只剩一次「超长开书」。
        Perf.finish("open_book", "reason=dedupe")
        Perf.finish("first_frame", "reason=dedupe")
        if self._open_e2e then self._open_e2e = nil end
        return
    end
    self._open_chapter_key, self._open_chapter_at = _open_key, _open_now
    -- 0.6.214：切章等待卡片 + 落定后相邻章预取。after_open 仍只执行一次，
    -- 先收进度卡，再跑调用方原回调，避免回调异常把卡片永久留在屏幕上。
    local _finish_switch = self:_beginChapterSwitch(book, chapters, index)
    local _user_after_open = after_open
    -- 0.6.214（rev2）：相邻章预取改由阅读进度触发，落定后不再起 2s/6s 定时器。
    -- 当前章每页的页码变化都会走 _maybePrefetchAdjacentByPage。
    self._page_prefetch_chapter, self._page_prefetch_last = nil, nil
    self._page_prefetch_next, self._page_prefetch_prev = false, false
    after_open = function()
        _finish_switch()
        if _user_after_open then
            Err.safe("ui", "chapter.after_open", nil, _user_after_open)
        end
    end
    -- 0.6.229：漫画快速通道会在下面提前 return 到 downloadComicAndOpen，
    -- 落点包装必须在这里统一挂好；旧写法放在 HTML 分支末尾，漫画永远拿不到
    -- land，结果顺着 sidecar 旧页码落到第 7/8 页（不是章首/章末）。
    if land == "start" or land == "end" then
        local _base_after = after_open
        after_open = function()
            if _base_after then Safe.safe(_base_after) end
            if isComic(book) then
                -- 漫画换章后连续点击/滑动还有残余翻页事件，单靠一次 GotoPage 会被推走。
                self:_armComicLanding(index, land)
            end
            if land == "end" then
                guard(function() self:_landingAtChapterEnd(index) end)
            else
                guard(function() self:_landingAtChapterStart(index, true) end)
            end
        end
    end
    self:traceStart(book, index, land or "open")
    Perf.begin("open_at_chapter")
    Perf.mark("at_begin")
    Perf.finish("open_book")
    -- 0.6.151（D20）：用户已经点进来了，在途的目录预取（最多 2 条、最长 30s）
    -- 继续跑只会和开书抢同一路网络；这里 terminate + waitpid 收掉。
    guard(function() self:_cancelBgDirPrefetch("open_book") end)
    -- 0.6.151（D19）：旧命名（书名+32位hash）的 .html/.cbz/_.comic 迁到新主干，
    -- 免得改名/升级后缓存全成孤儿，用户看着「缓存过却又要重下」。
    if type(book) == "table" then Safe.safe(migrateLegacyBookFiles, book) end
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
    -- 0.6.186（R12）：旧版本可能存过 0 / 负数 / 超大值（手改或旧 UI 遗留）。
    -- 这里统一夹到 1..200，和设置页「±」的上限一致；超界一次拼出超大 HTML 会卡死 UI。
    if max_chapters < 1 then max_chapters = 1 end
    if max_chapters > 200 then max_chapters = 200 end
    if tonumber(self:getSetting("max_chapters", "3")) ~= max_chapters then
        self:saveSetting("max_chapters", tostring(max_chapters))
    end
    -- 0.6.165（Batch2）：批次不再只按章数切，按「目标字节」扫描本地已连续缓存的章节。
    -- 默认 400KB（可配置 150–800KB）；最多放到 max_chapters×4 章，避免一次拼出超大 HTML。
    local target_kb = tonumber(self:getSetting("batch_target_kb", "400")) or 400
    target_kb = math.max(150, math.min(800, target_kb))
    local target_bytes = target_kb * 1024
    local hard_end = math.min(#chapters, index + max_chapters * 4 - 1)
    local byte_last = index - 1
    local bytes = 0
    local batch_texts = {}
    for i = index, hard_end do
        local ch_i = chapters[i]
        local text = self.chapter_cache:get(book, i, ch_i and ch_i.url)
        if not text then break end
        batch_texts[i] = text
        bytes = bytes + #text + 64
        byte_last = i
        if bytes >= target_bytes then break end
    end
    local count_last = math.min(index + max_chapters - 1, #chapters)
    local last = math.min(#chapters, math.max(count_last, byte_last))
    -- 后台本地预加载范围 = 实际批次上界（至少配置章数，最多按字节目标扩展）。
    -- 目录里的缓存高亮也按这个范围变化，与「服务器缓存预加载章节数」解耦：
    -- 服务器缓存只由正文「缓存」按钮按需触发，不再顺带放大本地预加载。
    local bg_last = last
    -- 先取第一章原始 HTML：既能判断漫画，也能复用成正文（不重复请求）
    local raw, raw_ok = nil, false
    -- 0.6.142：缓存分片带章节身份，读的时候把本章 url 一起传进去做校验
    local cur_ch = type(chapters) == "table" and chapters[index] or nil
    -- 0.6.160（D29）：占位打开标记——只对本次 openAtChapter 生效，读完即清。
    local ph_skip = false
    if SHARED._ph_skip_net == index then
        ph_skip = true
        SHARED._ph_skip_net = nil
    end
    local cached_first = batch_texts[index] or self.chapter_cache:get(book, index, cur_ch and cur_ch.url)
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
        if has_cbz or isComic(book) then
            Plog.dlog("comic_open", "fast_path index=%d reason=%s bytes=%d", index,
                has_cbz and "local_cbz" or "known_comic", fileSize(cbz_local))
            -- 0.6.229（体验）：先把落点页写进侧车（docsettings.last_page），
            -- KOReader 读侧车时会直接打开在该页——不再「先按上次读到的页画一帧、
            -- 再被钉回目标页」闪一下。锁和 pin 仍保留，作为兜底。
            -- 侧车预写必须等布局建好再做（end 落点要知道本话末页是第几页），
            -- 所以只透传意图，真正的写在 downloadComicAndOpen 的 openIt 里。
            self._comic_prime_land = land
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
    if not cached_first and not pre_intro_done and not ph_skip then
        -- 0.7.22（P1）：这里原来在 UI 线程同步 getBookContentRaw（timeout=10），
        -- 弱网/后端慢时点书/换章整屏冻 10s。改为「先开占位页 + 后台补」：
        -- 起后台预取（fork 落 chapter_cache / 写漫画标记），当前先用占位页开文档，
        -- 正文一落盘由 _watchPlaceholderFill 自动重开本章（漫画由子进程写标记后，
        -- watch 侧认 isComic 改走漫画通道）。没有 fork 的老环境保留原同步兜底。
        local defer_ok = false
        guard(function()
            self:_prefetchCurrentContent(book, chapters, index, true)
            local k = tostring(book.bookUrl or book.name or "") .. "#" .. tostring(index)
            defer_ok = SHARED._prefetch_tasks and SHARED._prefetch_tasks[k] ~= nil
        end)
        if defer_ok then
            ph_skip = true
            Plog.dlogw("open_chapter", "defer_net index=%d reason=placeholder_first", index)
        else
            local ok, html = guard(function()
                return self.client:getBookContentRaw(chapters[index], book, { retry = false, timeout = 10 })
            end)
            if ok and type(html) == "string" then
                raw, raw_ok = html, true
                content_src = "network"
                -- 漫画判定：只数图片 URL（>=2 张），不按正文长度（漫画页 JS 文本很长）
                local urls = self.client:extractImageUrls(html)
                if looksLikeComic(html, urls) then
                    writeComicMark(book, "images=" .. tostring(#urls))
                    return self:downloadComicAndOpen(book, chapters, index, after_open)
                end
            end
        end
    end
    if not cached_first and raw_ok then
        cached_first = self.client:toText(raw)
        if cached_first and cached_first ~= "" then
            self.chapter_cache:put(book, index, cached_first, cur_ch and cur_ch.url)
        end
    end
-- 0.6.117：目录首章常是「序章/简介/设定」聚合节点（无 url 或正文为空），resolveReadableIndex 不跳过它，openAtChapter(1) 取空 → 弹窗 → 翻不到序章页尾。
-- 序章→第一章走 onEndOfBook 拿到的是有 url 的章，故一向正常。正解：这类非标准正文章正文为空时用 book 简介（首页 hero 同字段集 + intro_text 清洗）兜底并写缓存；
-- 只对特殊章兜底，有 url 的正常章节取不到正文仍照旧报错，不掩盖真网络故障。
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
                -- 0.6.203：占位正文不再写章节标题。chapterBlock 已经把标题画成 <h2>
                -- （crengine 据此生成原生 TOC），正文再写一遍就是用户截图里的「双标题」。
                cached_first = "　　（本章暂无内容）\n"
            end
            if Autotest.enabled() then
                Autotest.logf("intro fallback index=%s len=%d", tostring(index),
                    cached_first and #cached_first or 0)
            end
        end
    end
    if not cached_first or cached_first == "" then
-- 0.6.122：这里不再弹窗、不再 return——凡取不到正文都用「章节标题（退化到书名）」占位继续开文档，换章绝不中断。
-- 0.6.119 的「标题关键词」判据枚举不全：无 url 卷节点、有 url 但正文为空的节点、参数快照丢 book 的二次调用都会漏，漏一个就弹窗 + return。
-- 用户看到一屏占位标题（可翻页/再切章），远好过打断式弹窗；真实故障靠 dlog 落盘诊断（开关在「测试管理」）。
        local ch = type(chapters) == "table" and chapters[index] or nil
        local title = ch and tostring(ch.title or ch.name or "") or ""
        local has_url = ch and (
            (type(ch.url) == "string" and ch.url ~= "")
            or (type(ch.chapterUrl) == "string" and ch.chapterUrl ~= ""))
        local fallback_title = title ~= "" and title or tostring(book.name or _("序章"))
        -- 0.6.203：占位正文只放「怎么办」的提示，不再把标题写第二遍。
        -- 标题由 chapterBlock 的 <h2> 负责，正文里再写一遍就是「双标题」（截图 3）。
        -- 占位必须非空：否则 contig_end 不推进，读者会被赶回「正文获取失败」弹窗。
        cached_first = "　　（正文没取到，可能是书源失效；可在工具栏「切换」换源后点「刷新」重试）\n"
        content_src = "placeholder"
        if Autotest.enabled() then
            Autotest.logf("final intro fallback index=%s title=%s", tostring(index), fallback_title)
        end
        if os.getenv("XREAD_DIAG") == "1" then
            print(string.format("[XREAD_DIAG] final_fallback index=%s title=%s has_url=%s len=%d",
                tostring(index), title, tostring(has_url), #cached_first))
        end
        Plog.dlogw("intro_fallback", "index=%s title=%s has_url=%s len=%d",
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
    -- 0.6.171 修复「打开书黑屏」：
    -- 网络取正文失败时 cached_first 是「简介/章节标题占位」，它**故意不写缓存**；
    -- 原来循环第一轮 get 就是 nil → 立刻 break → 只写出 <head><body>，正文为空，
    -- 打开后就是一屏黑/白。首章必须无条件落进 parts。
    local first_text = batch_texts[index] or self.chapter_cache:get(book, index, cur_ch and cur_ch.url); batch_texts[index] = nil
    if not first_text or first_text == "" then first_text = cached_first end
    if first_text and first_text ~= "" then
        -- 0.6.203：占位提示已经在 cached_first 里，这里不再拼一遍（原来标题 + 提示各来一次）
        parts[#parts + 1] = chapterBlock(
            chapters[index] and chapters[index].title or ("第" .. index .. "章"),
            tostring(first_text))
        contig_end = index
    end
    for i = index + 1, last do
        local ch_i = chapters[i]
        local text = batch_texts[i] or self.chapter_cache:get(book, i, ch_i and ch_i.url); batch_texts[i] = nil
        if not text then break end
        parts[#parts + 1] = chapterBlock(
            chapters[i] and chapters[i].title or ("第" .. i .. "章"), text)
        contig_end = i
    end
    -- 一个字都没有时不要打开空白文档，直接提示（比黑屏可诊断）
    if contig_end < index then
        self:showInfo(_("正文获取失败，请稍后重试或切换书源"))
        self:_closeSwitchOverlay()
        return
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
        Safe.probe(os.remove, path)
        self:showInfo(_("写入缓存失败（可能磁盘已满）"))
        self:_closeSwitchOverlay()
        return
    end
    SHARED.book, SHARED.chapters, SHARED.index = book, chapters, index
    -- doc_last 必须是「真正写进文件的最后一章」：原来填的是计划范围的上界 last，
    -- 中途某章没缓存上时上界比实际大，TOC 条目数就和 doc_count 对不上，
    -- 页码→章节换算会走进比例兜底，显示成完全不相干的章节。
    SHARED.doc_first, SHARED.doc_last = index, math.max(index, contig_end)
    -- 0.6.176：记账必须带「这份账属于哪个文件」。页脚换算要靠它判断
    -- 「SHARED 的章范围是不是屏上这份文档的」，错位时不能再拿它钉章。
    SHARED.doc_path = path
    -- 0.6.176：把「这次写出的文件里到底有几章」记一条正常级别日志。
    -- 之后后台补章会把文件追加变长，doc_first/doc_last 却要等 hotReload 才更新，
    -- 页脚对不上时，拿这条和 footer_page 的 first/last 一比就能看出记账过期。
    Plog.dlog("open_range", "file=%s first=%d last=%d bytes=%s",
        tostring(path and path:match("[^/\\]+$")), index, contig_end, tostring(wrote))
    -- 0.6.105：file_last = 「磁盘文件里实际写入的最后一章」。
    -- 与 doc_last（当前已加载进阅读器的文档章数）分开：后台补章会把新章追加到文件，
    -- 但没有 hotReload 之前阅读器里的文档还是旧的，二者不能混用。
    SHARED.file_last = math.max(index, contig_end)
    SHARED.txt_path, SHARED.txt_size = path, fileSize(path)
    -- 0.6.138 全流程日志：文档拼装结果（写进文件的章节范围 / 体积 / 正文来源）
    Plog.tlog("open.written", "path=%s src=%s chapters=%d..%d bytes=%d first_len=%d cost_ms=%d",
        tostring(path), tostring(content_src or "?"), index, math.max(index, contig_end),
        tonumber(SHARED.txt_size) or 0, #tostring(cached_first or ""),
        math.floor(((Trace.open_trace_t0 and (wallClock() - Trace.open_trace_t0)) or 0) * 1000))
    Perf.mark("at_written")
    Perf.finish("open_at_chapter")
    if os.getenv("XREAD_AUTOTEST") == "opentime" then
        Autotest.log("opentime: html_written=" .. autotest_now())
    end
    -- 进度上报异步化：不让它阻塞文档打开（失败也不影响阅读）
    -- 0.6.196（A4）：改到子进程。原来这里的 saveBookProgress 是同步 HTTP（超时 5s，
    -- token 过期时还会先登录一次），跑在 UI 线程上，弱网/后端慢时就是开书后 0.5s
    -- 突然卡一下。子进程失败静默，下次开书/退出会再报，语义不变。
    Timer.after(Timer.key_for(self, "open_chapter.sync_report"), 0.5, function()
        local book_url = book.bookUrl or book.name
        local zero = math.max(0, index - 1)
        Plog.tlogd("sync.submit", "zero=%d via=open", zero)
        local client, meta_cache = self.client, self.meta_cache
        -- 0.7.19：开章上报一并落盘标题口径章号（openAtChapter 的 chapters 成 upvalue）。
        local forked = self:_spawnNetTask(function()
            guard(function() client:saveBookProgress(book, zero) end)
            guard(function() meta_cache:updateShelfProgress(book_url, zero, os.time(), chapters) end)
        end, function()
            guard(function() if meta_cache:orderDirty() then meta_cache:notifyOrderDirty() end end)
        end)
        if not forked then
            -- 没有 ffiutil 的老环境：只写本地书架，不在 UI 线程发请求
            Plog.dlogw("sync_open_report", "skip reason=no_fork chapter=%d", index)
            guard(function() meta_cache:updateShelfProgress(book_url, zero, os.time(), chapters) end)
        end
    end)
    -- 开发验收：XREAD_AUTOTEST_JUMP=<章号> 首份文档真正打开（after_open）后再跳章；
    -- 旧写法固定 3s 后跳，首开慢时会和并发 switchDocument 撞车被吞掉。
    local jump_to
    if Autotest.enabled() and not SHARED._autotest_jump_done then
        jump_to = tonumber(os.getenv("XREAD_AUTOTEST_JUMP") or "")
        if jump_to and jump_to > 0 then SHARED._autotest_jump_done = true end
    end
    -- 开书全程静默：不再弹「已就绪 X 章 / 正在打开」提示；剩余章节后台补，退出书籍即中断。
    -- 0.7.44：后台补章也等 after_open 后再启动，避免子进程把后续章追加进正被
    -- crengine 解析的 HTML（解析结果比 doc_last 多一章会让页脚错章）。
    local pending_bg_job
    if contig_end < bg_last then
        pending_bg_job = {
            client = self.client,
            cache = self.chapter_cache,
            book = book,
            chapters = chapters,
            path = path,
            start_index = index,
            end_index = contig_end,
            next = contig_end + 1,
            last = bg_last,
            target_bytes = target_bytes,
        }
    end
    if pending_bg_job or jump_to then
        local base_after_open = after_open
        after_open = function()
            if base_after_open then Safe.safe(base_after_open) end
            local job = pending_bg_job
            pending_bg_job = nil
            if SHARED.txt_path ~= path or SHARED.book ~= book then return end
            if job then guard(function() startBg(job) end) end
            if jump_to then
                Timer.after(Timer.key_for(self, "open_chapter.autotest_jump"), 0.8, function()
                    local _jt = XUtil.resolveReadableIndex(chapters, jump_to, 1) or jump_to
                    self:openAtChapter(book, chapters, _jt, nil, "start")
                end)
            end
        end
    end
-- 首页/书架留在窗口栈当底衬：ReaderUI 是 covers_fullscreen 的，盖上去不会被画出来；先关掉会露一帧文件管理器
-- （真机表现为点书闪一下 xread_books 目录）；返回时直接复用，也不用重取书架。
-- 0.6.101：后台预缓存「上一章」正文到 chapter_cache（不写进当前 HTML、不动打开定位、不改「预加载章节数」配置），
-- 正文点「上一章」时缓存命中直接拼进文档秒开；失败静默，下次开书再补。
    self:_precachePrevChapter(book, chapters, index)
    -- 0.6.165（P-07）：旧批次 HTML + sidecar 回收放到下一帧，避免影响开书首屏。
    UIManager:nextTick(function()
        local n, freed = cleanupOldBatches(book, index)
        if n > 0 then
            Plog.dlog("batch_cleanup", "kept=%d..%d removed=%d freed=%dKB",
                math.max(1, index - 1), index + 1, n, math.floor(freed / 1024))
        end
    end)
    -- 取消还在排队的封面下载：让开书前的网络/事件循环不被封面任务占着
    self._cover_generation = (self._cover_generation or 0) + 1
-- 0.6.149（D11）：跳章/续章必须落到「目标章第一页」。每章独立 html，crengine sidecar 记着该文件上次页码，
-- 目录点第 300 章可能落在 300 文件的上次页码（实测 58/58），pageChapterIndex 再算出 304 章 —— 用户看到「跳章不准、错章」。
-- 开书（恢复进度）不传 land，沿用 sidecar 续读页码；显式跳章才强制章首。0.6.229 起落点包装已上移到 openAtChapter 顶部（漫画快速通道共用），此处不重复。
    self:_openHtmlSeamless(path, after_open)
    if ph_skip then
        Plog.dlogw("placeholder_open", "index=%d path=%s", index, tostring(path))
        self:_watchPlaceholderFill(book, chapters, index, path)
    end
end

function XRead:_watchPlaceholderFill(book, chapters, index, path, tries)
    tries = (tries or 0) + 1
    if tries > 240 then
        Plog.dlogw("placeholder_fill", "give_up index=%s tries=%d", tostring(index), tries)
        return
    end
    if SHARED.book ~= book or SHARED.index ~= index or SHARED.txt_path ~= path then
        Plog.dlogd("placeholder_fill", "abandon index=%s user_left=1", tostring(index))
        return
    end
    local ch = chapters and chapters[index]
    local filled = self.chapter_cache:has(book, index, ch and (ch.url or ch.chapterUrl))
    local comic = (not filled) and isComic(book)
    if filled then
        Plog.dlog("placeholder_fill", "ok index=%d tries=%d wait=%.1fs", index, tries, tries * 0.5)
    elseif comic then
        -- 0.7.22（P1）：后台预取发现是漫画只写漫画标记、不写文本缓存；
        -- 不认标记就会对着一屏占位文字白等满 120s。
        Plog.dlog("placeholder_fill", "comic_mark index=%d tries=%d wait=%.1fs", index, tries, tries * 0.5)
    end
    if filled or comic then
        guard(function() ProgressToast.close() end)
        -- 0.7.22（P1）：占位补正文的重开不能被 0.6s 同章去重吞掉
        -- （占位页开得快、缓存落得也快时，重开可能落在窗口内 → 占位页卡死）。
        self._open_chapter_key, self._open_chapter_at = nil, 0
        self:openAtChapter(book, chapters, index, nil, "start")
        return
    end
    Timer.after(Timer.key_for(self, "open_chapter.placeholder_fill"), 0.5, function()
        self:_watchPlaceholderFill(book, chapters, index, path, tries + 1)
    end)
end

end

return M
