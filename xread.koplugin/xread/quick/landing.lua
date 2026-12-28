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
    local SHARED = env.SHARED; local api = {}
    local function _beginChapterTurn(reason) return Turn.begin(SHARED, reason) end
    local function pageOf(ui)
        local pager = ui and (ui.paging or ui.rolling)
        local cur = pager and tonumber(pager.current_page)
        if cur == nil and ui and ui.document and ui.document.getCurrentPage then
            guard(function() cur = tonumber(ui.document:getCurrentPage()) end)
        end
        return cur
    end
    local function tocEntries(ui)
        local toc = ui and ui.toc and ui.toc.toc
        local out = {}
        if type(toc) ~= "table" then return out end
        for _, e in ipairs(toc) do
            local t = e and e.title
            if type(t) == "string" and t:gsub("%s", "") ~= "" then out[#out + 1] = e end
        end
        return out
    end
    local function resolveTarget(self, ui, doc, plan)
        local cl = SHARED.session:get("comic_layout")
        if type(cl) == "table" and #cl > 0 then
            local sp, ep = ComicLayout.rangeOf(cl, plan.index)
            ep = comicDocPages(env, plan.index, ui) or ep
            local target = (plan.mode == "end") and ep or sp
            if target and target >= 1 then return tonumber(target), tonumber(ep), true end
        end
        if plan.mode == "start" then
            local entries = tocEntries(ui)
            local k = (tonumber(plan.index) or 0) - (tonumber(SHARED.session:get("doc_first")) or 1) + 1
            if k < 1 then k = 1 end
            local target = tonumber(entries[k] and entries[k].page)
            local range_end
            local nxt = tonumber(entries[k + 1] and entries[k + 1].page)
            if nxt and nxt > 1 then range_end = nxt - 1 end
            if not target or target < 1 then
                local df = tonumber(SHARED.session:get("doc_first")) or plan.index
                if df == plan.index then target = 1 end
            end
            if target and target >= 1 then return target, nil, range_end, true end
            return nil
        end
        local entries = tocEntries(ui)
        if #entries >= 2 then
            local p2 = tonumber(entries[2] and entries[2].page) or 0
            if p2 > 1 then return p2 - 1, nil, p2 - 1, true end
        end
        local dl = tonumber(SHARED.session:get("doc_last")) or plan.index
        local df = tonumber(SHARED.session:get("doc_first")) or plan.index
        if dl <= plan.index and df == plan.index then
            local pages = 0
            guard(function()
                local footer = ui.view and ui.view.footer
                pages = tonumber(footer and footer.pages) or 0
            end)
            if pages < 1 then
                guard(function() pages = tonumber(doc.getPageCount and doc:getPageCount()) or 0 end)
            end
            if pages >= 1 then return pages, nil, pages, true end
        end
        return nil
    end
    local function validPlan(self, plan)
        if not plan or plan.settled then return nil end
        if SHARED.tasks:get("_comic_land_gen") ~= plan.gen then return nil end
        if (self._open_gen or 0) ~= plan.open_gen then return nil end
        local ui = SHARED.runtime:get("ui") or Context.current(self)
        local doc = ui and ui.document
        if not doc or (SHARED.session:get("txt_path") and SHARED.session:get("txt_path") ~= doc.file) then return nil end
        if tonumber(SHARED.session:get("index")) ~= tonumber(plan.index) then return nil end
        return ui, doc
    end
    local function finishPlan(self, plan, reason)
        if SHARED.tasks:get("_comic_land_gen") ~= plan.gen then return end
        plan.settled = true
        if SHARED.tasks:get("_comic_land_lock") == plan then
            SHARED.tasks:set("comic_landing", "_comic_land_lock", nil)
        end
        Plog.dlog("chapter_land", "settle index=%s mode=%s gotos=%s reason=%s",
            tostring(plan.index), tostring(plan.mode), tostring(plan.gotos or 0), tostring(reason))
        if Autotest.enabled() then
            Autotest.logf("chapter_land settle index=%s mode=%s gotos=%s reason=%s",
                tostring(plan.index), tostring(plan.mode), tostring(plan.gotos or 0), tostring(reason))
        end
        Timer.next_tick(function()
            if SHARED.tasks:get("_comic_land_gen") ~= plan.gen then return end
            if SHARED.tasks:get("_chapter_turning") then Turn.finish(SHARED) end
        end, Timer.book_scope())
    end
    local function applyGoto(self, ui, plan, target)
        plan.gotos = (plan.gotos or 0) + 1
        local cur = pageOf(ui)
        Plog.dlog("chapter_land", "goto=%s index=%s mode=%s from=%s to=%s",
            tostring(plan.gotos), tostring(plan.index), tostring(plan.mode), tostring(cur), tostring(target))
        if Autotest.enabled() then
            Autotest.logf("chapter_land goto=%s index=%s mode=%s from=%s to=%s",
                tostring(plan.gotos), tostring(plan.index), tostring(plan.mode), tostring(cur), tostring(target))
        end
        guard(function() ui:handleEvent(Event:new("GotoPage", target)) end)
        if plan.gotos == 1 then
            guard(function() SHARED.services.reader_page.refreshReaderChrome(self) end)
            guard(function() Footer.refreshChapterSoon(self, plan.index) end)
        end
        if pageOf(ui) == target then
            finishPlan(self, plan, "reached")
            return true
        end
        return false
    end
    local function checkPlan(self, plan, step)
        local ui, doc = validPlan(self, plan)
        if not ui then return end
        local target = resolveTarget(self, ui, doc, plan)
        if target then
            plan.target = target
            local cur = pageOf(ui)
            if cur == target then finishPlan(self, plan, "reached") return end
            if (plan.gotos or 0) == 0 then
                applyGoto(self, ui, plan, target)
                return
            end
            if (plan.gotos or 0) == 1 and step >= 2 then
                applyGoto(self, ui, plan, target)
                return
            end
        end
        if step >= 9 then
            finishPlan(self, plan, target and "unconfirmed" or "unresolved")
        end
    end
    local LAND_STEPS = { {2,0.08}, {3,0.18}, {4,0.35}, {5,0.65}, {6,1.0}, {7,1.5}, {8,2.0}, {9,2.6} }
    function api._cancelLanding(self, reason, finish_turn)
        local plan = SHARED.tasks:get("_comic_land_lock")
        local gen = (SHARED.tasks:get("_comic_land_gen") or 0) + 1
        SHARED.tasks:set("comic_landing", "_comic_land_gen", gen)
        SHARED.tasks:set("comic_landing", "_comic_land_lock", nil)
        if plan then plan.settled = true end
        if finish_turn and SHARED.tasks:get("_chapter_turning") then Turn.finish(SHARED) end
        if plan then
            Plog.dlog("chapter_land", "cancel index=%s mode=%s reason=%s",
                tostring(plan.index), tostring(plan.mode), tostring(reason))
            if Autotest.enabled() then
                Autotest.logf("chapter_land cancel index=%s mode=%s reason=%s",
                    tostring(plan.index), tostring(plan.mode), tostring(reason))
            end
        end
    end
    function api._installChapterTurnBridge(self)
        local ui = Context.current(self)
        local pager = (ui and ui.paging) or (ui and ui.rolling)
        if not pager or pager._xread_chapter_bridge then return end
        pager._xread_chapter_bridge = true
        local owner = self
        local orig = pager.onGotoViewRel
        if type(orig) ~= "function" then return end
        local is_rolling = (ui and ui.rolling == pager)
        local function posOf(self_pager)
            local view = self_pager.view
            if is_rolling and view and view.view_mode == "scroll" then
                return tostring(self_pager.current_pos or 0)
            end
            return tostring(self_pager.current_page or 0)
        end
        pager.onGotoViewRel = function(self_pager, diff, no_page_turn, ...)
            local doc = self_pager.ui and self_pager.ui.document
            local probe = (no_page_turn == true)
            local is_xread = doc and doc.file and SHARED.session:get("txt_path") == doc.file
                and SHARED.session:get("book") and type(SHARED.session:get("chapters")) == "table" and #SHARED.session:get("chapters") > 0
            if probe or type(diff) ~= "number" or (diff ~= 1 and diff ~= -1)
                or not is_xread then
                return orig(self_pager, diff, no_page_turn, ...)
            end
            local lock = SHARED.tasks:get("_comic_land_lock")
            if lock then
                if SHARED.tasks:get("_comic_land_gen") == lock.gen and not lock.settled
                    and tonumber(SHARED.session:get("index")) == tonumber(lock.index) then
                    api._cancelLanding(owner, "user_input")
                    if SHARED.tasks:get("_chapter_turning") then Turn.finish(SHARED) end
                else
                    SHARED.tasks:set("comic_landing", "_comic_land_lock", nil)
                end
            end
            if SHARED.tasks:get("_chapter_turning") then
                if Autotest.enabled() then
                    Autotest.logf("chapter_turn swallow reason=turning diff=%s", tostring(diff))
                end
                return true
            end
            if diff > 0 then
                return orig(self_pager, diff, no_page_turn, ...)
            end
            local comic_doc = SHARED.session:get("is_comic") and doc and doc.file
                and doc.file:lower():sub(-4) == ".cbz"
            local comic_cross = false
            if comic_doc then
                local cl = SHARED.session:get("comic_layout")
                local idx = tonumber(SHARED.session:get("index"))
                local sp, ep
                if type(cl) == "table" and #cl > 0 and idx then
                    sp, ep = ComicLayout.rangeOf(cl, idx)
                    ep = comicDocPages(env, idx, self_pager and self_pager.ui) or ep
                end
                local cur = tonumber(self_pager.current_page) or 0
                local at_top = 0
                guard(function() at_top = tonumber(self_pager:getTopPosition()) or 0 end)
                if sp and at_top <= 0.01 then
                    if diff > 0 and ep and cur >= 1 and cur < ep then
                        guard(function()
                            self_pager.ui:handleEvent(Event:new("GotoPage", cur + 1))
                        end)
                        return true
                    elseif diff > 0 then
                        return orig(self_pager, diff, no_page_turn, ...)
                    elseif cur > sp then
                        guard(function()
                            self_pager.ui:handleEvent(Event:new("GotoPage", cur - 1))
                        end)
                        return true
                    else
                        comic_cross = true
                    end
                end
            end
            local before = posOf(self_pager)
            local ret
            if comic_cross then
                ret = true
            else
                ret = orig(self_pager, diff, no_page_turn, ...)
                if posOf(self_pager) ~= before then
                    return ret
                end
            end
            local first = tonumber(SHARED.session:get("doc_first")) or 1
            local proposed = first - 1
            if proposed < 1 then
                return ret
            end
            local target = XUtil.resolveReadableIndex(SHARED.session:get("chapters"), proposed, -1)
            if not target or target < 1 then
                return ret
            end
            _beginChapterTurn("prev_bridge")
            if Autotest.enabled() then
                Autotest.logf("chapter_turn bridge prev from=%s to=%s",
                    tostring(first), tostring(target))
            end
            Timer.next_tick(function()
                SHARED.services.backend.runQuiet(owner, function()
                    local ret_open = SHARED.services.open_chapter.openAtChapter(owner, SHARED.session:get("book"), SHARED.session:get("chapters"), target, nil, "end")
                    if ret_open == false then Turn.finish(SHARED) end
                end)
            end, Timer.book_scope())
            return true
        end
    end
    function api._armComicLanding(self, index, mode)
        local gen = (SHARED.tasks:get("_comic_land_gen") or 0) + 1
        local plan = {
            gen = gen,
            open_gen = self._open_gen or 0,
            index = tonumber(index) or index,
            mode = (mode == "end") and "end" or "start",
            gotos = 0,
            settled = false,
        }
        SHARED.tasks:set("comic_landing", "_comic_land_gen", gen)
        SHARED.tasks:set("comic_landing", "_comic_land_lock", plan)
        Plog.dlog("chapter_land", "arm index=%s mode=%s gen=%s open_gen=%s",
            tostring(index), tostring(plan.mode), tostring(gen), tostring(plan.open_gen))
        local scope = Timer.book_scope()
        guard(function() checkPlan(self, plan, 1) end)
        if plan.settled then return end
        for _, item in ipairs(LAND_STEPS) do
            local step, delay = item[1], item[2]
            Timer.fire("landing", delay, function()
                if SHARED.tasks:get("_comic_land_gen") ~= gen or plan.settled then return end
                guard(function() checkPlan(self, plan, step) end)
            end, scope)
        end
    end
    function api._landingAtChapterEnd(self, index)
        api._armComicLanding(self, index, "end")
    end
    function api._landingAtChapterStart(self, index, force)
        api._armComicLanding(self, index, "start")
    end
    SHARED.services.comic_landing = api
end
return M