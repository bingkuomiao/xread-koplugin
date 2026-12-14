-- xread/quick/landing.lua —— 换章桥、漫画落点、章首/章末落点。
-- 0.6.283：原嵌在 onReaderReady 内部定义，现独立成模块；reader_page 在原来那段位置
-- 调一次 install(env)，定义时机与旧版完全一致。

local Autotest = require("xread.core.autotest")
local ComicLayout = require("xread.reader.comic_layout")
local Context = require("xread.core.context")
local Event = require("ui/event")
local Footer = require("xread.reader.reader_footer")
local Plog = require("xread.core.plog")
local UIManager = require("ui/uimanager")
local XUtil = require("xread.core.util")
local _ = require("gettext")
local Common = require("xread.quick.common")
local guard = Common.guard
local comicDocPages = Common.comicDocPages
local Turn = require("xread.quick.turn")
local Timer = require("xread.core.timer")

local M = {}

function M.setup(env)
    local XRead = env.XRead
    local SHARED = env.SHARED
    local pageChapterIndex = env.pageChapterIndex
    local function _beginChapterTurn(reason) return Turn.begin(SHARED, reason) end
    local function _endChapterTurn() return Turn.finish(SHARED) end

    function XRead:_installChapterTurnBridge()
        local ui = Context.current(self)
        local pager = (ui and ui.paging) or (ui and ui.rolling)
        if not pager or pager._xread_chapter_bridge then return end
        pager._xread_chapter_bridge = true
        local owner = self
        local orig = pager.onGotoViewRel
        if type(orig) ~= "function" then return end
        local is_rolling = (ui and ui.rolling == pager)

        -- 当前位置：scroll 模式用精确像素位置 current_pos，其余用页码 current_page。 用 tostring 比较避免浮点/整数类型差异造成的误判。
        local function posOf(self_pager)
            local view = self_pager.view
            if is_rolling and view and view.view_mode == "scroll" then
                return tostring(self_pager.current_pos or 0)
            end
            return tostring(self_pager.current_page or 0)
        end

        pager.onGotoViewRel = function(self_pager, diff, no_page_turn, ...)
            local doc = self_pager.ui and self_pager.ui.document
            -- 只接管 xread 书的单个 ±1 翻页；no_page_turn=true 是搜索等探测调用，放行。
            -- 按键翻页第二参是 key table，不是 true，不会被误当探测。
            local probe = (no_page_turn == true)
            local is_xread = doc and doc.file and SHARED.txt_path == doc.file
                and SHARED.book and type(SHARED.chapters) == "table" and #SHARED.chapters > 0
            if probe or type(diff) ~= "number" or (diff ~= 1 and diff ~= -1)
                or not is_xread then
                return orig(self_pager, diff, no_page_turn, ...)
            end

            -- 0.6.229：漫画换章落点锁期间，残余的连续翻页一律吞掉并钉回目标页。 换章中（_chapter_turning）也必须吞，不能再交回原生——旧写法把排队中的
            -- 翻页打到刚打开的新包上，正是「下一章不是第一页 / 上一章不是最后一页」。
            local lock = SHARED._comic_land_lock
            if lock then
                if SHARED.is_comic and tonumber(SHARED.index) == tonumber(lock.index) then
                    -- 0.6.229：锁期间「往前翻」一律吞掉并钉回目标页（残余连滑会把 落点推走：16/16 → 15/16、13/13 → 12/13）。
                    -- 「往后翻」只在落点是章末（mode=end）时吞：章末再往后就是换下一话， 残余右滑会凭空跳章；落点是章首时放行，用户能立刻正常往下读。
                    if diff > 0 and lock.mode ~= "end" then
                        -- 用户主动往下读了：锁立即失效，免得 1.5s/2.0s 的补钉又把他翻回章首。
                        if SHARED._comic_land_gen == lock.gen then
                            SHARED._comic_land_lock = nil
                        end
                        return orig(self_pager, diff, no_page_turn, ...)
                    end
                    guard(function() owner:_enforceComicLanding() end)
                    if Autotest.enabled() then
                        Autotest.logf("chapter_turn swallow reason=comic_land diff=%s index=%s",
                            tostring(diff), tostring(lock.index))
                    end
                    return true
                end
                SHARED._comic_land_lock = nil
            end
            if SHARED._chapter_turning then
                if Autotest.enabled() then
                    Autotest.logf("chapter_turn swallow reason=turning diff=%s", tostring(diff))
                end
                return true
            end

            -- 往后翻：一律交回 KOReader 原生。章内一页页翻；到本批末尾原生发 EndOfBook，由 XRead:onEndOfBook 续开下一批。绝不再预判边界换章——
            -- 那会把章内翻页全吞掉（0.6.113 bug）。
            if diff > 0 then
                return orig(self_pager, diff, no_page_turn, ...)
            end

            -- 0.6.229（缺陷修复）：漫画是「一话一包」，不再用「位置是否变了」猜边界。 实测 20:46:08：落第2话页末 13/13 后再往前翻，orig 已经把页码翻到
            -- 12， 但 posOf 前后读到的值相同 → 桥误判「已在章首」→ 直接换第1话并落它的页末。 用户看到的就是「跨章落点是对的，再往前翻却整话跳走」。改成按布局判边界：
            -- 只有 cur<=sp（本话第 1 页、且没在页内上滚）才算到章首，其余一律章内翻页。
            local comic_doc = SHARED.is_comic and doc and doc.file
                and doc.file:lower():sub(-4) == ".cbz"
            local comic_cross = false
            if comic_doc then
                local cl = SHARED.comic_layout
                local idx = tonumber(SHARED.index)
                local sp, ep
                if type(cl) == "table" and #cl > 0 and idx then
                    sp, ep = ComicLayout.rangeOf(cl, idx)
                    ep = comicDocPages(env, idx, self_pager and self_pager.ui) or ep
                end
                local cur = tonumber(self_pager.current_page) or 0
                -- 页内还有滚动量（放大/长图没到页顶）：先交原生上滚，不跳页也不跳话。
                local at_top = 0
                guard(function() at_top = tonumber(self_pager:getTopPosition()) or 0 end)
                if sp and at_top <= 0.01 then
                    -- 漫画的 orig 依赖像素边界判定：整页贴合时一次 -1 往往只是「回到页顶」 而不真的翻页（真机上就表现为「再往前翻没反应 / 直接跳上一话」）。
                    -- 这里按布局直接翻页，保证「一次手势=一页」，边界才换话。
                    if diff > 0 and ep and cur >= 1 and cur < ep then
                        guard(function()
                            self_pager.ui:handleEvent(Event:new("GotoPage", cur + 1))
                        end)
                        return true
                    elseif diff > 0 then
                        return orig(self_pager, diff, no_page_turn, ...)  -- 章末：交原生发 EndOfBook
                    elseif cur > sp then
                        guard(function()
                            self_pager.ui:handleEvent(Event:new("GotoPage", cur - 1))
                        end)
                        return true
                    else
                        comic_cross = true   -- 已在章首，换上一话
                    end
                end
            end

            -- 文本（HTML）仍用「位置是否真的变了」判定；漫画上面已经判过了。
            local before = posOf(self_pager)
            local ret
            if comic_cross then
                ret = true
            else
                ret = orig(self_pager, diff, no_page_turn, ...)
                if posOf(self_pager) ~= before then
                    return ret   -- 章内正常往前翻了一页，放行
                end
            end

            -- 已到本文档最前面（KOReader 此时不发任何事件）→ 换全书上一章 0.6.116：目录里夹着 isVolume 卷标题（无正文），往前必须跳过它，
            -- 否则落到卷节点取空正文 → 弹「没有获取到正文」（序章/第一章边界复现）。
            local first = tonumber(SHARED.doc_first) or 1
            local proposed = first - 1
            if proposed < 1 then
                return ret   -- 已是全书第 1 章，放行（卷节点由下面的 resolveReadableIndex 跳过）
            end
            local target = XUtil.resolveReadableIndex(SHARED.chapters, proposed, -1)
            if not target or target < 1 then
                return ret   -- 前面只剩卷标题，没有可读章，放行
            end

            _beginChapterTurn("prev_bridge")   -- 0.6.132：闭环，onReaderReady 解锁
            if Autotest.enabled() then
                Autotest.logf("chapter_turn bridge prev from=%s to=%s",
                    tostring(first), tostring(target))
            end
            -- 落点：上一章最后一页，接上阅读点（0.6.112）。 0.6.229：落点由 openAtChapter 的 land="end" 统一处理（漫画快速通道也能走到）。
            UIManager:nextTick(function()
                owner:runQuiet(function()
                    owner:openAtChapter(SHARED.book, SHARED.chapters, target, nil, "end")
                end)
            end)
            return true
        end
    end

    -- 0.6.229：漫画换章落点锁。 漫画是「一话一包」，换包瞬间旧包的连续点击/滑动仍会落到新包上；只在 after_open 里 GotoPage
    -- 一次，会被随后几十毫秒内的残余翻页推走（日志实测：第2话落 7/9、 第3话落 8/9）。这里用短锁吞掉换章后的 ±1 翻页，并反复把页码钉回目标页。
    function XRead:_enforceComicLanding()
        local lock = SHARED._comic_land_lock
        if not lock then return false end
        local ui = SHARED.ui or Context.current(self)
        local doc = ui and ui.document
        if not doc or (SHARED.txt_path and SHARED.txt_path ~= doc.file) then return false end
        if tonumber(SHARED.index) ~= tonumber(lock.index) then return false end
        local cl = SHARED.comic_layout
        if type(cl) ~= "table" or #cl == 0 then return false end
        local sp, ep = ComicLayout.rangeOf(cl, lock.index)
        ep = comicDocPages(env, lock.index, ui) or ep
        if not sp then return false end
        local target = (lock.mode == "end") and ep or sp
        if not target or target < 1 then return false end
        local pager = ui.paging or ui.rolling
        local cur = pager and tonumber(pager.current_page)
        if cur ~= target then
            Plog.dlog("comic_land", "pin index=%s mode=%s from=%s to=%s",
                tostring(lock.index), tostring(lock.mode), tostring(cur), tostring(target))
            guard(function() ui:handleEvent(Event:new("GotoPage", target)) end)
            guard(function() self:_refreshReaderChromeFromPage() end)
            guard(function() Footer.refreshChapterSoon(self, lock.index) end)
        end
        return true
    end

    function XRead:_armComicLanding(index, mode)
        local gen = (SHARED._comic_land_gen or 0) + 1
        SHARED._comic_land_gen = gen
        SHARED._comic_land_lock = { index = tonumber(index) or index, mode = mode, gen = gen }
        Plog.dlog("comic_land", "arm index=%s mode=%s gen=%s",
            tostring(index), tostring(mode), tostring(gen))
        local function check(tag)
            if SHARED._comic_land_gen ~= gen then return end
            guard(function() self:_enforceComicLanding() end)
            if Autotest.enabled() then
                Autotest.logf("comic_land check=%s index=%s mode=%s", tostring(tag),
                    tostring(index), tostring(mode))
            end
        end
        UIManager:nextTick(function() check("tick") end)
        Timer.fire("landing", 0.25, function() check("0.25s") end)
        Timer.fire("landing", 0.60, function() check("0.6s") end)
        Timer.fire("landing", 1.00, function() check("1.0s") end)
        -- 0.6.229（缺陷）：落章末（mode=end）实测 1.25s 解锁后仍有残余翻页落到新包上—— 16/16 被推成 15/16、13/13 被推成 12/13（日志
        -- 20:02:27）。跨章连滑往往比 1.25s 长，所以章末落点的锁窗口放宽到 2.4s，期间每个翻页事件都钉回页末。
        -- 章首落点（mode=start）只需要盖住「换包瞬间那一下」，锁久了会让用户刚到章首 想往前翻却点不动，因此保持 1.2s。
        local hold = (mode == "end") and 2.40 or 1.20
        if hold >= 1.50 then
            Timer.fire("landing", 1.50, function() check("1.5s") end)
        end
        if hold >= 2.00 then
            Timer.fire("landing", 2.00, function() check("2.0s") end)
        end
        Timer.fire("landing", hold, function()
            if SHARED._comic_land_gen == gen then
                SHARED._comic_land_lock = nil
                if Autotest.enabled() then Autotest.log("comic_land unlock") end
            end
        end)
    end

    -- 0.6.112：换章落点——跳到「index 章」（新文档的第一章）的最后一页。 openAtChapter 拼的 HTML 从 index 章开始，文档中第 1 个章节块就是它；
    -- 若拼进了后续章节，TOC 第 2 条的起始页 -1 即为本章最后一页；只有一章时用总页数。 在新文档 after_open 回调里调用，必要时延后到下一 tick 让 TOC/布局稳定。
    function XRead:_landingAtChapterEnd(index)
        -- settled：只在「拿真实目标（漫画布局或 TOC）」落过一次之后才为真。 为了等小说 TOC 建好，本函数会延后重试几次；如果不设这个闸，重试会在 2.6s
        -- 时把用户已经翻走的页码硬拽回落点（实测 117：用户 +1 到 13，又被拉回 12）。
        local settled = false
        local function jump()
            -- 0.6.115 关键修复：after_open = function() owner:_landingAtChapterEnd(target) end 里的 owner
            -- 是「触发换章」的旧插件实例，它的 Context.current(self) 仍指向旧 ReaderUI； switchDocument 新建的 ReaderUI
            -- 只记在模块级 SHARED.ui（onReaderReady 里刷新）。 若用旧 ui 取到旧文档，SHARED.txt_path(新章) ~= doc.file(旧章)
            -- 会直接 return， GotoPage 从未发出 → 落到新文档第一页。这就是「跳章后往前翻落到上一章首页」的根因。
            -- 正常续章不经过桥（上一章已在同一个拼好的文档里，章内往前翻即可），故不复现。
            local ui = SHARED.ui or Context.current(self)
            local doc = ui and ui.document
            if not doc or (SHARED.txt_path and SHARED.txt_path ~= doc.file) then return end
            local target_page = nil
            -- 0.6.138：漫画包优先——目标话在包内的最后一页。 CBZ 没有 TOC，靠布局才能算出「这一话的末页」；一话一包时它就是包的末页，
            -- 历史的多话一包同样适用（别再用整包 pages，那会落到后面几话的末页上）。
            local from_real = false
            local cl = SHARED.comic_layout
            if type(cl) == "table" and #cl > 0 then
                local _sp, ep = ComicLayout.rangeOf(cl, index)
                ep = comicDocPages(env, index, ui) or ep
                if ep then target_page, from_real = ep, true end
            end
            local toc = ui.toc and ui.toc.toc
            if not target_page and type(toc) == "table" and #toc >= 2 then
                -- crengine 会为 <title> 生成一条空标题 TOC 条目（page=1）。_injectTocFromText
                -- 会清理它，但本回调可能早于清理完成；这里按同一口径再过滤一次， 否则未清理时 toc[2] 实为第 1 章，page-1 会落回第一页。
                local chapters = {}
                for _, e in ipairs(toc) do
                    local t = e and e.title
                    if type(t) == "string" and t:gsub("%s", "") ~= "" then
                        chapters[#chapters + 1] = e
                    end
                end
                -- 第 2 章起始页 - 1 = 第 1 章（目标章）末页
                if #chapters >= 2 then
                    local p2 = tonumber(chapters[2] and chapters[2].page) or 0
                    if p2 > 1 then target_page, from_real = p2 - 1, true end
                end
            end
            if not target_page then
                local pages = 0
                guard(function()
                    local footer = ui.view and ui.view.footer
                    pages = tonumber(footer and footer.pages) or 0
                end)
                if pages < 1 then
                    guard(function() pages = tonumber(doc.getPageCount and doc:getPageCount()) or 0 end)
                end
                if pages > 1 then target_page = pages end
            end
            if target_page and target_page > 0 then
                guard(function() ui:handleEvent(Event:new("GotoPage", target_page)) end)
                guard(function() Footer.refreshChapterSoon(self, index) end)
                if from_real then settled = true end
            end
        end
        -- 0.6.229（缺陷）：换包后第一帧画的是 doc sidecar 里的旧页码（日志实测第1话 先出 10/14 再 pin 到
        -- 14/14），用户看到的就是「落到不是上一话末页」。 漫画布局在 openIt 里已经算好、不依赖 TOC，after_open 时（resume 前、setDirty
        -- 后、真正重绘前）同步跳一次，首帧就是目标页；原先的 nextTick/延后补跳保留作兜底。 小说 TOC 可能还没建好，仍只走 nextTick。
        if type(SHARED.comic_layout) == "table" and #SHARED.comic_layout > 0 then
            guard(jump)
            Timer.fire("landing", 0.5, function() guard(jump) end)
        else
            -- 0.6.229（缺陷）：小说 TOC 是异步建的，nextTick 时往往还没建好， target_page 只能退回 pages（新文档整本末页）或干脆拿不到 →
            -- 停在首页。 实测 117 有一轮反向跨章落到 1/19（应落 6）。补几次幂等重试等 TOC 就绪。
            UIManager:nextTick(jump)
            Timer.fire("landing", 1.0, function() if not settled then guard(jump) end end)
            Timer.fire("landing", 1.8, function() if not settled then guard(jump) end end)
            Timer.fire("landing", 2.6, function() if not settled then guard(jump) end end)
        end
    end

    -- 0.6.149：换章落点——保证阅读位置落在「index 章」（新文档的第一章）的页范围内。 为什么必须有：crengine 会给每个 html 建 sidecar，记住上次读到的页码。
    -- 目录点第 300 章时新文档若是以前读过（或恰好继承了大页码），会落在该文件 的旧页码上（实测 300 文件落到 58/58），pageChapterIndex 顺着页码算出 304
    -- 章， 表现为「点第 300 章却显示 304 章 / 错章正文」。开书恢复进度同理：后端只记章号， sidecar 却可能停在本批的后面几章（实测开书应落 421，实际落到 422）。
    -- force=true：显式跳章/续章，一律落章首；force=false：开书恢复，页码在章内就保留， 越界（落到后面的章）才纠正回章首。
    function XRead:_landingAtChapterStart(index, force)
        local function jump()
            local ui = SHARED.ui or Context.current(self)
            local doc = ui and ui.document
            if not doc or (SHARED.txt_path and SHARED.txt_path ~= doc.file) then return end
            local target_page, range_end = nil, nil
            local cl = SHARED.comic_layout
            if type(cl) == "table" and #cl > 0 then
                local sp, ep = ComicLayout.rangeOf(cl, index)
                target_page, range_end = sp, ep
            else
                local toc = ui.toc and ui.toc.toc
                if type(toc) == "table" then
                    -- 与 _injectTocFromText 同口径：过滤掉 <title> 生成的空标题条目
                    local entries = {}
                    for _, e in ipairs(toc) do
                        local t = e and e.title
                        if type(t) == "string" and t:gsub("%s", "") ~= "" then
                            entries[#entries + 1] = e
                        end
                    end
                    local k = (tonumber(index) or 0) - (tonumber(SHARED.doc_first) or 1) + 1
                    if k < 1 then k = 1 end
                    target_page = tonumber(entries[k] and entries[k].page)
                    local nxt = tonumber(entries[k + 1] and entries[k + 1].page)
                    if nxt and nxt > 1 then range_end = nxt - 1 end
                end
            end
            local f = ui.view and ui.view.footer
            local pageno = tonumber(f and f.pageno) or 1
            if not range_end then range_end = tonumber(f and f.pages) or pageno end
            if not target_page or target_page < 1 then target_page = 1 end
            if force or pageno < target_page or pageno > range_end then
                guard(function() ui:handleEvent(Event:new("GotoPage", target_page)) end)
                guard(function() self:_refreshReaderChromeFromPage() end)
                -- 0.6.171：落点后强制重算页脚章节名，避免页尾停上一章
                guard(function() Footer.refreshChapterSoon(self, index) end)
            end
        end
        -- 0.6.229（缺陷）：同上——漫画在 after_open 里同步落章首，首帧即第 1 页。
        if type(SHARED.comic_layout) == "table" and #SHARED.comic_layout > 0 then
            guard(jump)
            Timer.fire("landing", 0.5, function() guard(jump) end)
        else
            UIManager:nextTick(jump)
        end
        -- TOC 可能比首帧晚一拍建好，1.0s 后再对一次（幂等）
        Timer.fire("landing", 1.0, function() guard(jump) end)
    end
end

return M
