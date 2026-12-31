-- xread.koplugin/xread/uikit/repaint.lua 刷新 / 延迟任务的合并器。  背景：e-ink 上一次 "full" 刷新是真实的物理全刷（PW3 约 300~500ms 黑白闪），
local UIManager = require("ui/uimanager")
local Timer = require("xread.core.timer")
local logger = require("logger")
local Geom = require("ui/geometry")
local Geometry = require("xread.uikit.modal_geometry")
local Err = require("xread.core.err")
local guard = Err.scope("repaint", "repaint.guard").safe
local function probe(fn, ...) return Err.probe("repaint", "repaint.probe", fn, ...) end
local M = {}
local _timers = {}
local _paints = {}
local _freeze = { gen = 0, active = false, orig_repaint = nil, defer_gen = nil }
local _after_paint = {}
local _after_paint_hooked = false
local function installAfterPaintHook()
    if _after_paint_hooked then return end
    local orig = UIManager._repaint
    if type(orig) ~= "function" then return end
    _after_paint_hooked = true
    local wrapper
    local function unhook()
        if UIManager._repaint == wrapper then UIManager._repaint = orig end
        _after_paint_hooked = false
    end
    wrapper = function(...)
        local frozen = _freeze.active
        orig(...)
        if frozen or #_after_paint == 0 then return end
        local cbs = _after_paint
        _after_paint = {}
        unhook()
        for i = 1, #cbs do guard(cbs[i]) end
    end
    UIManager._repaint = wrapper
end
function M.on_after_paint(cb)
    if type(cb) ~= "function" then return end
    installAfterPaintHook()
    if not _after_paint_hooked then return end
    _after_paint[#_after_paint + 1] = cb
end
M.stats = {
    full_requests = 0,
    full_issued = 0,
    full_merged = 0,
    paint_requests = 0,
    paint_issued = 0,
    paint_merged = 0,
    debounce_calls = 0,
    debounce_cancelled = 0,
    debounce_runs = 0,
    full_commit = 0,    -- A 类立即刷次数
    full_after = 0,     -- B 类合并后实际刷次数
}
local function perf(fmt, ...)
    if os.getenv("XREAD_PERF_LOG") ~= "1" then return end
    local ok, msg = guard(string.format, fmt, ...)
    if not ok then return end
    probe(function() logger.dbg("[XRead][Perf] " .. msg) end)
end
local _full_mode_cache
function M.full_mode()
    if _full_mode_cache then return _full_mode_cache end
    local forced = os.getenv("XREAD_REPAINT_MODE")
    if forced == "full" or forced == "ui" or forced == "partial" or forced == "fast" then
        _full_mode_cache = forced
        probe(function() logger.info("[XRead][Repaint] force=" .. forced) end)
        return _full_mode_cache
    end
    _full_mode_cache = "full"
    guard(function()
        local Device = require("device")
        if Device and Device.hasEinkScreen and not Device:hasEinkScreen() then
            _full_mode_cache = "ui"
        end
    end)
    return _full_mode_cache
end
function M.panel_mode()
    local forced = os.getenv("XREAD_REPAINT_MODE")
    if forced == "ui" or forced == "full" then return forced end
    local ok, eink = guard(function()
        local Device = require("device")
        return Device and Device.hasEinkScreen and Device:hasEinkScreen() == true
    end)
    if ok and eink then return "[partial]" end
    return "ui"
end
function M.soft_panel_mode()
    local forced = os.getenv("XREAD_REPAINT_MODE")
    if forced == "ui" or forced == "full" then return forced end
    local ok, eink = guard(function()
        local D = require("device")
        return D and D.hasEinkScreen and D:hasEinkScreen() == true
    end)
    if ok and eink then return "[ui]" end
    return "ui"
end
function M.night_panel_mode()
    local ok, eink = guard(function() local D = require("device"); return D and D.hasEinkScreen and D:hasEinkScreen() == true end)
    local forced = os.getenv("XREAD_REPAINT_MODE")
    if not (ok and eink) then return "ui" end
    return (forced == "ui" or forced == "full") and forced or "[partial]"
end
local _home_full_once = false
local _night_full_depth = 0
local _night_comic_file, _night_comic_page, _night_comic_turns
local NIGHT_COMIC_FULL_TURNS = 4
local _night_text_file, _night_text_page, _night_text_chapter = nil, nil, nil
local HOME_SHELF_FULL_EVERY, _home_shelf_turns = 6, 0
local _gc16_wrapped = false
-- 0.8.130：书本地夜晚（全局未反色、正文源色为深色）与白天屏保/唤醒过渡
-- 同样需要「高保真 GC16 + 非闪」上屏，避免白天 full 波形先黑后白。
local _book_night_dark = false
local _quiet_gc16 = { active = false, until_ts = nil }
local function quiet_now()
    local ok, socket = probe(require, "socket")
    if ok and socket and type(socket.gettime) == "function" then return socket.gettime() end
    return os.time()
end
local function quiet_gc16_active()
    if not _quiet_gc16.active then return false end
    local until_ts = _quiet_gc16.until_ts
    if until_ts and quiet_now() >= until_ts then
        _quiet_gc16.active = false; _quiet_gc16.until_ts = nil
        return false
    end
    return true
end
function M.set_book_night_dark(dark) _book_night_dark = dark == true end
function M.begin_quiet_gc16() _quiet_gc16.active = true; _quiet_gc16.until_ts = nil end
function M.end_quiet_gc16(window)
    if not _quiet_gc16.active then return end
    _quiet_gc16.until_ts = quiet_now() + (tonumber(window) or 2)
end
function M.clear_quiet_gc16() _quiet_gc16.active = false; _quiet_gc16.until_ts = nil end
function M.quiet_gc16_active() return quiet_gc16_active() end
local function install_night_gc16_ui()
    if _gc16_wrapped then return end
    local ok = guard(function()
        local Device = require("device")
        local screen = Device and Device.screen
        if not screen or type(screen.refreshUIImp) ~= "function" then return false end
        if screen.waveform_ui == nil or screen.waveform_full == nil then return false end
        if screen._xread_night_gc16 then return true end
        local orig_ui = screen.refreshUIImp
        screen.refreshUIImp = function(self, x, y, w, h, dither)
            if not M.night_eink() and not quiet_gc16_active() then return orig_ui(self, x, y, w, h, dither) end
            local saved = self.waveform_ui
            self.waveform_ui = self.waveform_full
            local ok_call, result = guard(orig_ui, self, x, y, w, h, dither)
            self.waveform_ui = saved
            if not ok_call then
                probe(function() logger.warn("[XRead][Repaint] night GC16 UI refresh failed", tostring(result)) end)
                return nil
            end
            return result
        end
        screen._xread_night_gc16 = true
        return true
    end)
    _gc16_wrapped = ok == true
end
function M.night_eink()
    local ok, eink_night = guard(function()
        local D = require("device")
        if not (D and D.hasEinkScreen and D:hasEinkScreen() == true) then return false end
        if D.screen and D.screen.night_mode then return true end
        if not _book_night_dark then return false end
        -- 只有当前最上层可见阅读器才按夜间刷新处理；回到首页/书架即恢复日间策略。
        local stack = (UIManager and UIManager._window_stack) or {}
        for i = #stack, 1, -1 do
            local w = stack[i] and stack[i].widget
            if w then
                if w.name == "xread_home" then return false end
                if w.name == "ReaderUI" or (w.document and w.document.file) then return true end
            end
        end
        return false
    end)
    return ok and eink_night == true
end
function M.arm_home_full(mode)
    if mode ~= "full" or not M.night_eink() then return false end
    _home_full_once = true; return true
end
function M.cancel_home_full() _home_full_once = false end
local function night_comic_target(self)
    local ok, info = guard(function()
        local stack = (self and self._window_stack) or {}
        for i = #stack, 1, -1 do
            local w = stack[i] and stack[i].widget
            if w then
                if w.name == "xread_home" then return nil end
                local doc = w.document
                if w.name == "ReaderUI" or (doc and doc.file) then
                    local f = doc and tostring(doc.file or "") or ""
                    local l = f:lower()
                    local page = (type(doc.getCurrentPage) == "function") and doc:getCurrentPage() or nil
                    if l:sub(-4) == ".cbz" or l:sub(-4) == ".cbr" then
                        return { file = f, page = page, comic = true, ui = w }
                    end
                    if page ~= nil then return { file = f, page = page, comic = false, ui = w } end
                    return nil
                end
            end
        end
        return nil
    end)
    return ok and type(info) == "table" and info or nil
end
local _night_text_chapter_resolver = nil
function M.set_night_text_chapter_resolver(fn)
    _night_text_chapter_resolver = type(fn) == "function" and fn or nil
end
local function night_text_chapter(reader)
    if type(_night_text_chapter_resolver) ~= "function" then return nil end
    local ui = reader and reader.ui
    if not (ui and ui.document and reader.page ~= nil) then return nil end
    local ok, idx = guard(_night_text_chapter_resolver, ui, reader.page)
    return ok and tonumber(idx) or nil
end
-- 所有进入原始 _refresh 的调用都走深度放行：_refresh 碰撞合并会递归 self:_refresh，避免合并出的 full 再被夜间策略降级。
local function night_call_base(orig, self, mode, region, dither)
    _night_full_depth = _night_full_depth + 1; local ok, res = probe(orig, self, mode, region, dither); _night_full_depth = _night_full_depth - 1
    if not ok then error(res) end
    return res
end
local function night_call_full(orig, self, region, dither) return night_call_base(orig, self, "full", region, dither) end -- 真实 full 走递归深度放行封装
function M.night_modal_no_dim()
    return M.night_eink()
end
function M.catalog_mode(dark)
    local ok, mode = guard(function()
        local Device = require("device")
        if not (Device and Device.hasEinkScreen and Device:hasEinkScreen() == true) then return "ui" end
        local screen = Device.screen
        if dark == true or (screen and screen.night_mode) then return M.night_panel_mode() end
        return "[partial]"
    end)
    return ok and mode or "ui"
end
-- 当前模块的夜间刷新策略；由 UIManager._refresh 的固定中继每帧动态调用。
function M._night_refresh_dispatch(self, orig, mode, region, dither)
    if M.night_eink() then
        if _night_full_depth > 0 then return night_call_base(orig, self, mode, region, dither) end
        if _home_full_once and mode == "full" then _home_full_once = false; _home_shelf_turns = 0; return night_call_full(orig, self, region, dither) end
        if quiet_gc16_active() then
            if mode == "full" or mode == "partial" or mode == "flashui" or mode == "flashpartial" then mode = "ui"
            elseif mode == "[partial]" then mode = "[ui]" end
            return night_call_base(orig, self, mode, region, dither)
        end
        local reader = night_comic_target(self)
        if not reader then
            _night_comic_file, _night_comic_page, _night_comic_turns = nil, nil, 0
            _night_text_file, _night_text_page, _night_text_chapter = nil, nil, nil
        elseif reader.comic then
            _night_text_file, _night_text_page, _night_text_chapter = nil, nil, nil
            if (mode == "full" or mode == "partial") and region == nil and reader.page ~= nil and (_night_comic_file ~= reader.file or _night_comic_page ~= reader.page) then
                local first = _night_comic_file ~= reader.file or _night_comic_page == nil; _night_comic_file, _night_comic_page = reader.file, reader.page; _night_comic_turns = first and 0 or (_night_comic_turns + 1)
                if first or _night_comic_turns >= NIGHT_COMIC_FULL_TURNS then
                    if not first then _night_comic_turns = 0 end; probe(function() logger.info("[XRead][Repaint] night comic full", "page=", tostring(reader.page), "first=", tostring(first)) end); return night_call_full(orig, self, region, dither)
                end
                probe(function() logger.info("[XRead][Repaint] night comic partial", "page=", tostring(reader.page)) end)
                return night_call_base(orig, self, "partial", region, dither)
            end
        else
            _night_comic_file, _night_comic_page, _night_comic_turns = nil, nil, 0
            local prev_chapter = _night_text_chapter
            local file_changed = _night_text_file ~= reader.file
            local page_changed = reader.page ~= nil and _night_text_page ~= nil and reader.page ~= _night_text_page
            if file_changed then
                _night_text_file, _night_text_page = reader.file, reader.page
            end
            local chapter = (file_changed or page_changed or prev_chapter == nil) and night_text_chapter(reader) or prev_chapter
            local chapter_changed = chapter ~= nil and prev_chapter ~= nil and chapter ~= prev_chapter
            if chapter ~= nil then _night_text_chapter = chapter end
            if page_changed then _night_text_page = reader.page end
            if chapter_changed then
                probe(function() logger.info("[XRead][Repaint] night text full", "reason=", "chapter", "from=", tostring(prev_chapter), "to=", tostring(chapter), "page=", tostring(reader.page)) end)
                -- 章节切换/跳转走 UPDATE_MODE_FULL 硬件全刷（region=nil 整屏 + mode="full"）；同章翻页仍走局部非闪 GC16。
                return night_call_full(orig, self, nil, dither)
            end
            if page_changed then
                probe(function() logger.info("[XRead][Repaint] night text ui", "page=", tostring(reader.page), "chapter=", tostring(chapter)) end)
            end
        end
        if mode == "full" or mode == "partial" or mode == "flashui" or mode == "flashpartial" then mode = "ui" elseif mode == "[partial]" then mode = "[ui]" end
        return night_call_base(orig, self, mode, region, dither)
    end
    _night_comic_file, _night_comic_page, _night_comic_turns = nil, nil, 0
    _night_text_file, _night_text_page, _night_text_chapter = nil, nil, nil
    if quiet_gc16_active() then
        if mode == "full" or mode == "partial" or mode == "flashui" or mode == "flashpartial" then mode = "ui"
        elseif mode == "[partial]" then mode = "[ui]" end
        return night_call_base(orig, self, mode, region, dither)
    end
    if mode == "flashui" or mode == "flashpartial" then
        local home_active = false
        guard(function() for i = #(self._window_stack or {}), 1, -1 do local w = self._window_stack[i] and self._window_stack[i].widget; local name = w and w.name; if name == "xread_home" then home_active = true; break elseif name == "ReaderUI" or name == "FileManager" then home_active = false; break end end end)
        if home_active then mode = "[partial]" end
    end
    return night_call_base(orig, self, mode, region, dither)
end
function M.disable_auto_full_refresh()
    local ok, eink = guard(function()
        local D = require("device"); return D and D.hasEinkScreen and D:hasEinkScreen() == true
    end)
    if not (ok and eink) then return end
    guard(function() UIManager.FULL_REFRESH_COUNT = 0; UIManager.refresh_count = 0 end)
    guard(function() if G_reader_settings then G_reader_settings:saveSetting("refresh_on_chapter_boundaries", false) end end)
    guard(function()
        if type(UIManager.ToggleNightMode) ~= "function" or UIManager._xread_quiet_toggle then return end
        local orig = UIManager.ToggleNightMode
        UIManager.ToggleNightMode = function(self, ...) local r = orig(self, ...); self.FULL_REFRESH_COUNT = 0; return r end
        UIManager._xread_quiet_toggle = true
    end)
    guard(function()
        if type(UIManager.setRefreshRate) ~= "function" or UIManager._xread_quiet_rate then return end
        local orig = UIManager.setRefreshRate
        UIManager.setRefreshRate = function(self, ...) local r = orig(self, ...); self.FULL_REFRESH_COUNT = 0; return r end
        UIManager._xread_quiet_rate = true
    end)
    guard(function()
        if type(UIManager._refresh) ~= "function" then return end
        local base = UIManager._xread_refresh_base
        if not base then
            -- 0.8.100~0.8.109 旧版热更新遗留闭包：从其 orig 上值取回原始 _refresh，再交给新中继。
            if UIManager._xread_home_quiet and type(debug) == "table" and type(debug.getupvalue) == "function" then
                local i = 1
                while true do
                    local name, val = debug.getupvalue(UIManager._refresh, i)
                    if not name then break end
                    if name == "orig" and type(val) == "function" then base = val; break end
                    i = i + 1
                end
            end
            if not base then base = UIManager._refresh end
            UIManager._xread_refresh_base = base
        end
        UIManager._refresh = function(self, mode, region, dither)
            local R = package.loaded["xread.uikit.repaint"]
            if R and type(R._night_refresh_dispatch) == "function" then return R._night_refresh_dispatch(self, base, mode, region, dither) end
            return base(self, mode, region, dither)
        end
        UIManager._xread_home_quiet = true
    end)
    install_night_gc16_ui()
end
function M.transition_mode()
    local forced = os.getenv("XREAD_REPAINT_MODE")
    if forced == "full" or forced == "ui" or forced == "partial" or forced == "[partial]" or forced == "fast" then
        return forced
    end
    local ok, eink = guard(function()
        local Device = require("device")
        return Device and Device.hasEinkScreen and Device:hasEinkScreen() == true
    end)
    if ok and eink then return "[partial]" end
    return "ui"
end
local _home_night
function M.home_transition_mode()
    local forced = os.getenv("XREAD_REPAINT_MODE")
    if forced == "full" or forced == "ui" or forced == "partial" or forced == "[partial]" or forced == "fast" then return forced end
    local ok, eink = guard(function() local D = require("device"); return D and D.hasEinkScreen and D:hasEinkScreen() == true end); if not (ok and eink) then return "ui" end
    local night = false; guard(function() local s = require("device").screen; night = (s and s.night_mode) and true or false end)
    local changed = _home_night ~= nil and _home_night ~= night
    _home_night = night
    if night or changed then return M.full_mode() end
    return M.transition_mode()
end
function M.home_shelf_transition_mode()
    local forced = os.getenv("XREAD_REPAINT_MODE")
    if forced == "full" or forced == "ui" or forced == "partial" or forced == "[partial]" or forced == "fast" then return forced end
    if not M.night_eink() then _home_shelf_turns = 0; return M.home_transition_mode() end
    _home_shelf_turns = _home_shelf_turns + 1
    if _home_shelf_turns >= HOME_SHELF_FULL_EVERY then _home_shelf_turns = 0; probe(function() logger.info("[XRead][Repaint] home_shelf periodic full") end); return M.full_mode() end
    probe(function() logger.info("[XRead][Repaint] home_shelf mode=ui turn=" .. tostring(_home_shelf_turns) .. "/" .. tostring(HOME_SHELF_FULL_EVERY)) end)
    return "ui"
end
function M.setDirty(target, mode, region)
    if type(mode) == "function" then
        local raw = mode
        mode = function()
            local m, r = raw()
            if m == "full" then m = M.full_mode() end
            return m, r
        end
    elseif mode == "full" then
        mode = M.full_mode()
    end
    UIManager:setDirty(target, mode, region)
end
function M.home_set_dirty(target, region, mode)
    mode = mode or M.home_transition_mode()
    M.arm_home_full(mode)
    M.setDirty(target, mode, region)
    M.cancel_home_full()
    return mode
end
function M.home_show(widget, mode, region)
    mode = mode or M.home_transition_mode()
    M.arm_home_full(mode)
    UIManager:show(widget, mode, region)
    M.cancel_home_full()
    return mode
end

function M.region_of(...)
    local x1, y1, x2, y2
    for i = 1, select("#", ...) do
        local w = select(i, ...); local d = w and (w._screen_rect or w.dimen)
        if type(d) == "table" and d.x and d.y and d.w and d.h and d.w > 0 and d.h > 0 then
            local a, b, c, e = math.floor(d.x) - 2, math.floor(d.y) - 2, math.ceil(d.x + d.w) + 2, math.ceil(d.y + d.h) + 2
            x1 = (not x1 or a < x1) and a or x1; y1 = (not y1 or b < y1) and b or y1
            x2 = (not x2 or c > x2) and c or x2; y2 = (not y2 or e > y2) and e or y2
        end
    end
    if not x1 then return nil end
    x1, y1 = math.max(0, x1), math.max(0, y1)
    return Geom:new{ x = x1, y = y1, w = math.max(1, x2 - x1), h = math.max(1, y2 - y1) }
end
do
    local ok = guard(function()
        local Device = require("device")
        if not (Device and Device.hasEinkScreen and not Device:hasEinkScreen()) then return end
        if type(UIManager.setDirty) ~= "function" or UIManager._xread_fast_downgraded then return end
        local orig = UIManager.setDirty
        UIManager.setDirty = function(self, target, refreshtype, region, dithering)
            if refreshtype == "fast" then refreshtype = "ui" end
            return orig(self, target, refreshtype, region, dithering)
        end
        UIManager._xread_fast_downgraded = true
    end)
end
local function now()
    local ok, socket = probe(require, "socket")
    if ok and socket and socket.gettime then
        return socket.gettime()
    end
    return os.time()
end
function M.debounce(key, delay, fn)
    key = tostring(key or "")
    if key == "" or type(fn) ~= "function" then return end
    M.stats.debounce_calls = M.stats.debounce_calls + 1
    local previous = _timers[key]
    if previous then
        Timer.cancel("repaint.db." .. key)
        previous.cancelled = true
        M.stats.debounce_cancelled = M.stats.debounce_cancelled + 1
        perf("debounce cancel key=%s", key)
    end
    local entry = { scheduled_at = now() }
    entry.fn = function()
        if _timers[key] ~= entry then return end
        _timers[key] = nil
        if entry.cancelled then return end
        M.stats.debounce_runs = M.stats.debounce_runs + 1
        local ok, err = guard(fn)
        if not ok then
            guard(function()
                logger.warn("[XRead][Repaint] task failed", key, tostring(err))
            end)
        end
    end
    _timers[key] = entry
    Timer.after_global("repaint.db." .. key, delay or 0, entry.fn)
end
local _PAINT_RANK = { ui = 1, partial = 2, ["[partial]"] = 3, full = 4, flashpartial = 5 }
local function paint_rank(mode)
    return _PAINT_RANK[mode] or 1
end
function M.paint(key, mode, rect, window)
    key = tostring(key or "")
    if key == "" then return end
    if type(mode) ~= "string" or not _PAINT_RANK[mode] then mode = "ui" end
    M.stats.paint_requests = M.stats.paint_requests + 1
    if mode == "full" then M.stats.full_requests = M.stats.full_requests + 1 end
    local pending = _paints[key]
    if not pending then
        pending = { mode = mode, rect = rect, flush_at = now(), merged = 0 }
        _paints[key] = pending
        pending.timer = function()
            if _paints[key] ~= pending then return end
            _paints[key] = nil
            M.stats.paint_issued = M.stats.paint_issued + 1
            if pending.mode == "full" then M.stats.full_issued = M.stats.full_issued + 1 end
            perf("paint flush key=%s mode=%s waited=%.3f merged=%d",
                key, pending.mode, now() - pending.flush_at, pending.merged)
            guard(function()
                local m = pending.mode
                if m == "full" then m = M.full_mode() end
                UIManager:setDirty("all", m,
                    pending.rect and Geom:new(pending.rect) or nil)
            end)
        end
        Timer.after_global("repaint.paint." .. key, window or 0.12, pending.timer)
        return
    end
    if paint_rank(mode) > paint_rank(pending.mode) then
        pending.mode = mode
    end
    pending.rect = Geometry.union(pending.rect, rect)
    pending.merged = pending.merged + 1
    M.stats.paint_merged = M.stats.paint_merged + 1
    if mode == "full" then M.stats.full_merged = M.stats.full_merged + 1 end
    perf("paint merge key=%s mode=%s rect=%s", key, mode,
        pending.rect and string.format("%dx%d+%d+%d", pending.rect.w, pending.rect.h,
            pending.rect.x, pending.rect.y) or "all")
end
function M.full_later(key, delay, target) M.debounce(key, delay, function() M.setDirty(target or "all", "full") end) end
local SURFACE_KEY = "surface.after"
local surface_gen = 0   -- 代次：commit 后递增，使挂起的 after 回调自动失效
local DEFER_WINDOW = 0.25
function M.commit()
    surface_gen = surface_gen + 1
    M.cancel(SURFACE_KEY)
    if _freeze.defer_gen then
        local g = _freeze.defer_gen
        _freeze.defer_gen = nil
        if M.resume_render(g) then
            M.stats.full_commit = M.stats.full_commit + 1
            M.stats.full_defer_merged = (M.stats.full_defer_merged or 0) + 1
            perf("commit merged with deferred close")
            return
        end
    end
    UIManager:setDirty("all", M.full_mode())
    M.stats.full_commit = M.stats.full_commit + 1
end
function M.after(delay)
    local gen = surface_gen
    M.debounce(SURFACE_KEY, delay or 0.12, function()
        if gen ~= surface_gen then return end   -- 已被 commit 或更新的 after 取代
        UIManager:setDirty("all", M.full_mode())
        M.stats.full_after = M.stats.full_after + 1
    end)
end
function M.close(widget, mode, region)
    if not widget then return end
    surface_gen = surface_gen + 1
    M.cancel(SURFACE_KEY)
    if mode == "defer" then
        local gen = M.suspend_render(DEFER_WINDOW)
        if gen then
            _freeze.defer_gen = gen
            widget._xread_last_close_mode = "defer"
            UIManager:close(widget)
            M.stats.full_close_defer = (M.stats.full_close_defer or 0) + 1
            perf("close defer gen=%s", tostring(gen))
            return
        end
        mode = nil   -- 冻结不可用（拿不到 _repaint）：退回普通整屏 full
    end
    if not mode then mode = widget._xread_refresh_mode end
    local requested_full = (mode == "full")
    if requested_full then mode = M.full_mode() end
    local close_mode = mode or "ui"
    if region == nil then region = widget._xread_refresh_region end
    widget._xread_last_close_mode = close_mode
    UIManager:close(widget, close_mode, region)
    if close_mode == "full" then
        M.stats.full_close = (M.stats.full_close or 0) + 1
    end
    perf("close mode=%s region=%s", tostring(close_mode),
        region and "region" or "fullscreen")
end
function M.suspend_render(timeout)
    if not _freeze.active then
        local orig = UIManager._repaint
        if type(orig) ~= "function" then
            return nil
        end
        _freeze.orig_repaint = orig
        UIManager._repaint = function(self, ...)
            if _freeze.active then return end
            return orig(self, ...)
        end
        _freeze.active = true
    end
    _freeze.gen = _freeze.gen + 1
    local gen = _freeze.gen
    Timer.after_global("repaint.freeze." .. tostring(gen), timeout or 6, function()
        if _freeze.active and _freeze.gen == gen then
            guard(function() M.resume_render(gen) end)
        end
    end)
    perf("suspend_render gen=%d", gen)
    return gen
end
function M.resume_render(gen, mode_override, region)
    if not _freeze.active then return false end
    if gen and _freeze.gen ~= gen then return false end
    _freeze.active = false
    _freeze.defer_gen = nil
    if _freeze.orig_repaint then
        UIManager._repaint = _freeze.orig_repaint
    end
    local full_pending=false; for _,r in ipairs(UIManager._refresh_stack or {}) do if r.mode==M.full_mode() then full_pending=true end end
    guard(function() UIManager._refresh_stack = {} end)
    local mode = mode_override or M.transition_mode(); if full_pending then mode=M.full_mode() end
    M.arm_home_full(mode)
    M.setDirty("all", mode, region)
    M.cancel_home_full()
    perf("resume_render gen=%s mode=%s", tostring(gen), tostring(mode))
    return true
end
function M.resume_deferred()
    local g = _freeze.defer_gen
    if not g then return false end
    _freeze.defer_gen = nil
    if not (_freeze.active and _freeze.gen == g) then return false end
    _freeze.active = false
    if _freeze.orig_repaint then UIManager._repaint = _freeze.orig_repaint end
    guard(function() UIManager._refresh_stack = {} end)
    perf("resume_deferred gen=%s", tostring(g))
    return true
end
function M.flush_deferred() local ok = M.resume_deferred(); if ok then M.setDirty("all", M.transition_mode()) end; return ok end
function M.is_render_suspended()
    return _freeze.active == true
end
local _watch = {}
function M.screen_fingerprint()
    local ok, res, why = guard(function()
        local Screen = require("device").screen
        if not Screen or not Screen.bb then return nil, "no screen.bb" end
        local bb = Screen.bb
        local w  = tonumber(bb.w)
        local bh = tonumber(bb.h)
        local stride = tonumber(bb.stride)
        if not (w and bh and stride and w > 0 and bh > 0 and stride > 0) then
            return nil, "bad dims"
        end
        if bb.data == nil then return nil, "no bb.data" end
        local ffi = require("ffi")
        local p = ffi.cast("const uint8_t*", bb.data)
        local total = stride * bh
        local slots = 24 * 32
        local step = math.floor(total / slots)
        if step < 1 then step = 1 end
        local acc = 0
        local idx = 0
        for _ = 1, slots do
            idx = idx + step
            if idx >= total then break end
            acc = (acc * 33 + p[idx] + p[idx + 1]) % 4294967291
        end
        return acc, nil
    end)
    if not ok then return nil, tostring(res) end
    return res, why
end
local function input_frame()
    local ok, n = probe(function() return require("xread.core.idle").frame() end)
    return ok and tonumber(n) or nil
end
function M.full_if_changed(key, delay, baseline)
    key = tostring(key or "")
    if key == "" then return end
    local st
    if type(baseline) == "table" then
        st = baseline
        _watch[key] = st
    else
        st = _watch[key]
        if not st or baseline ~= nil then
            st = { base = baseline, skipped = 0, fired = 0 }
            _watch[key] = st
        end
    end
    if st.frame == nil then st.frame = input_frame() end
    M.debounce(key, delay, function()
        if _watch[key] ~= st then return end
        if type(st.skip) == "function" and st.skip() then st.skipped = st.skipped + 1; return end
        if st.frame ~= nil and input_frame() ~= st.frame then st.skipped = st.skipped + 1; return end
        local h = M.screen_fingerprint()
        if h == nil or st.base == nil then
            if h ~= nil then st.base = h end
            M.setDirty("all", M.transition_mode())
            st.fired = st.fired + 1
            return
        end
        if h ~= st.base then
            st.base = h
            st.fired = st.fired + 1
            M.setDirty("all", M.transition_mode())
            perf("settle fire key=%s", key)
        else
            st.skipped = st.skipped + 1
            perf("settle skip key=%s (no pixel change)", key)
        end
    end)
end
function M.settle_stats(key)
    local st = _watch[tostring(key or "")]
    if not st then return nil end
    return { skipped = st.skipped, fired = st.fired }
end
function M.cancel(key)
    local entry = _timers[tostring(key or "")]
    if not entry then return false end
    entry.cancelled = true
    Timer.cancel("repaint.db." .. key)
    _timers[key] = nil
    return true
end
function M.cancel_paint(key)
    key = tostring(key or "")
    local pending = _paints[key]
    if not pending then return false end
    _paints[key] = nil
    Timer.cancel("repaint.paint." .. key)
    return true
end
function M.cancel_all()
    for key, entry in pairs(_timers) do
        entry.cancelled = true
        _timers[key] = nil
    end
    for key, pending in pairs(_paints) do
        _paints[key] = nil
    end
    Timer.cancel_prefix("repaint.")
end
function M.is_pending(key)
    local entry = _timers[tostring(key or "")]
    return entry ~= nil and entry.cancelled ~= true
end
function M.pending_count()
    local n = 0
    for _, entry in pairs(_timers) do
        if not entry.cancelled then n = n + 1 end
    end
    return n
end
function M.stats_line()
    local s = M.stats
    return string.format(
        "paint req=%d issued=%d merged=%d full req=%d issued=%d merged=%d debounce call=%d cancel=%d run=%d",
        s.paint_requests, s.paint_issued, s.paint_merged,
        s.full_requests, s.full_issued, s.full_merged,
        s.debounce_calls, s.debounce_cancelled, s.debounce_runs)
end
M.disable_auto_full_refresh()
return M
