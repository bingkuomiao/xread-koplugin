local _ = require("gettext")
local Device = require("device")
local Geom = require("ui/geometry")
local InputContainer = require("ui/widget/container/inputcontainer")
local OverlapGroup = require("ui/widget/overlapgroup")
local UIManager = require("ui/uimanager")
local Timer = require("xread.core.timer")
local logger = require("logger")
local CLEAN_REFRESH_DELAY, CLEAN_REFRESH_DELAY_LOW = 2.8, 5.0
local UiScale = require("xread.uikit.ui_scale")
local Memory = require("xread.uikit.memory")
local Repaint = require("xread.uikit.repaint")
local Perf = require("xread.core.perf")
local Screen = Device.screen
local home_generation = 0
local Cards = require("xread.home.cards")
local Layout = require("xread.home.layout")
local IconRegistry = require("xread.uikit.icon_registry")
local Events = require("xread.home.events")
local U = require("xread.uikit.util")
local HomeWidget = InputContainer:extend{
    name = "xread_home",
    -- 0.7.64：插件自有窗口标记。KOReader 退出（Exit 事件）时由 XRead:onExit 按此标记
    -- 把插件压在 UIManager 窗口栈上的页面一并关掉，否则窗口栈不为空，退出会被兜住。
    _xread_owned = true,
    covers_fullscreen = true,
    stop_events_propagation = true,
    opts = nil,
    dimen = nil,
    header_dimen = nil,
    content_dimen = nil,
    section_dimen = nil,
    _miu_closed = false,
    _lifecycle_scope = nil,
    _quick_panel_pending = false,
}
function HomeWidget:_rebuild()
    local sp = Perf.seg("home_build")
    self:_clear_inactive_section_cache()
    UiScale.setDisplayMode(self.opts and self.opts.display_size or "standard")
    local m = self:_metrics()
    self._last_screen_w, self._last_screen_h = m.sw, m.sh
    self._last_rotation = Screen.getRotationMode and Screen:getRotationMode() or nil
    self._metrics_cache = m
    self.dimen = Geom:new{x = 0, y = 0, w = m.sw, h = m.sh}
    self.header_dimen = Geom:new{x = 0, y = 0, w = m.sw, h = math.min(m.sh, m.body_y)}
    self.content_dimen = Geom:new{x = 0, y = m.body_y, w = m.sw, h = math.max(1, m.sh - m.body_y)}
    self.section_dimen = self.content_dimen:copy()
    self:_register_top_swipe(m)
    local children = OverlapGroup:new{dimen = self.dimen:copy(), allow_mirroring = false}
    children[#children + 1] = Cards.background(m.sw, m.sh)
    self:_build_header(children, m)
    sp("header")
    local compact = tostring(self.opts.layout_style or "standard") == "compact"
    local static_body_layer = OverlapGroup:new{dimen = self.dimen:copy(), allow_mirroring = false}
    self:_build_sections(static_body_layer, m, compact, "static")
    sp("static")
    children[#children + 1] = static_body_layer
    self._static_body_layer = static_body_layer
    self._static_body_layer_index = #children
    local section_layer = OverlapGroup:new{dimen = self.dimen:copy(), allow_mirroring = false}
    self._building_shelf_slots={}
    self:_build_sections(section_layer, m, compact, "section")
    sp("section")
    local section_slots=self._building_shelf_slots
    self._building_shelf_slots=nil
    children[#children + 1] = section_layer
    self._section_layer = section_layer
    self._section_book_slots=section_slots
    self._section_layer_index = #children
    self:_remember_section_layer(self:_section_cache_id(self.opts),section_layer,self.section_dimen,section_slots)
    local previous = self[1]
    self[1] = children
    if previous and previous ~= children and previous.free then Cards.guard(previous.free, previous) end
end
function HomeWidget:update(opts, refresh_kind, skip_section_clean)
    local previous_region
    if refresh_kind == "section" and self.section_dimen then previous_region = self.section_dimen:copy()
    elseif refresh_kind == "header" and self.header_dimen then previous_region = self.header_dimen:copy()
    elseif refresh_kind == "content" and self.content_dimen then previous_region = self.content_dimen:copy()
    elseif refresh_kind == "page" and self.dimen then previous_region = self.dimen:copy() end
    -- 0.6.293：局部刷新传进来的是「补丁」而不是「全量 opts」（如统计卡算完只传
    -- {local_stats=...}）。原来直接整表替换，会把 title/account_name/shelf_books
    -- 等字段全丢掉，_rebuild() 于是回落到默认值：标题变外部品牌名、账号变「未登录」、
    -- 书架变空态。这里改成浅合并，补丁只覆盖自己带的键。
    if opts then
        local merged = {}
        local base = self.opts or {}
        for k, v in pairs(base) do merged[k] = v end
        for k, v in pairs(opts) do merged[k] = v end
        self.opts = merged
    else
        self.opts = self.opts or {}
    end
    if type(self.opts.on_interaction)=="function" then
        self._miu_resume_interaction_callback=self.opts.on_interaction
    end
    self:_rebuild()
    self:_mark_dirty(refresh_kind or "full", previous_region, skip_section_clean)
    return self
end
local Refresh = require("xread.home.home_view_refresh").setup{ UIManager = UIManager, Timer = Timer, UiScale = UiScale, Memory = Memory, Repaint = Repaint, Cards = Cards,
    Layout = Layout, IconRegistry = IconRegistry, U = U, Screen = Screen,
    CLEAN_REFRESH_DELAY = CLEAN_REFRESH_DELAY, CLEAN_REFRESH_DELAY_LOW = CLEAN_REFRESH_DELAY_LOW }
for name, fn in pairs(Refresh) do HomeWidget[name] = fn end
function HomeWidget:ensureLifecycleScope()
    local LC = package.loaded["xread.core.lifecycle"]
    if not LC or self._miu_closed then return self._lifecycle_scope end
    local cur = self._lifecycle_scope
    if cur and LC.alive(cur) then return cur end
    local home = LC.current("home") or (type(LC.acquire) == "function" and LC.acquire("home", "home")) or LC.app()
    local base = home or LC.app()
    if base and type(LC.task) == "function" then
        self._lifecycle_scope = LC.task("home_view:" .. tostring(self), base)
        if self.opts then self.opts._lifecycle_scope = base end
    else
        self._lifecycle_scope = base
    end
    return self._lifecycle_scope
end
function HomeWidget:init()
    local LC = package.loaded["xread.core.lifecycle"]
    local base_scope = (self.opts and self.opts._lifecycle_scope)
        or (LC and (LC.current("home") or LC.app()))
    self._lifecycle_scope = (LC and base_scope and LC.task and LC.task("home_view:" .. tostring(self), base_scope)) or base_scope
    self.key_events = self.key_events or {}
    local function addKey(name, keys)
        local list = self.key_events[name] or {}
        for _i, k in ipairs(keys or {}) do
            if k ~= nil and k ~= "" then list[#list + 1] = { k } end
        end
        self.key_events[name] = list
    end
    addKey("ShelfNext", { "Right" })
    addKey("ShelfPrevious", { "Left" })
    if Device:hasKeys() then
        if Device.input and Device.input.group and Device.input.group.Back then
            self.key_events.Back = {{Device.input.group.Back}}
        end
        self.key_events.Menu = {{"Menu"}}
        self.key_events.Home = {{"Home"}}
        if Device.input and Device.input.group then
            if Device.input.group.PgFwd then addKey("ShelfNext", Device.input.group.PgFwd) end
            if Device.input.group.PgBack then addKey("ShelfPrevious", Device.input.group.PgBack) end
        end
    end
    self:_rebuild()
end
function HomeWidget:onShelfNext()
    self:_notify_resume_interaction("page-next")
    if self.opts and self.opts.on_shelf_page then self.opts.on_shelf_page(1) end
    return true
end
function HomeWidget:onShelfPrevious()
    self:_notify_resume_interaction("page-previous")
    -- 0.6.276：首页是第 0 页，PgBack 没有上一页，不动作（与左箭头/向左滑一致）。
    return true
end
function HomeWidget:onMenu()
    self:_notify_resume_interaction("menu")
    logger.info("[XRead][Home] physical menu")
    if self.opts and self.opts.on_menu then self.opts.on_menu() end
    return true
end
function HomeWidget:onBack()
    self:_notify_resume_interaction("back")
    if self.opts and self.opts.on_back then
        local ok,handled=Cards.guard(self.opts.on_back)
        if ok and handled==true then
            logger.info("[XRead][Home] back handled by current section")
            return true
        end
    end
    -- The XRead home is the root page. Back must not leak to FileManager.
    logger.info("[XRead][Home] back consumed at root")
    return true
end
function HomeWidget:onHome()
    self:_notify_resume_interaction("home")
    logger.info("[XRead][Home] home consumed at root")
    return true
end
function HomeWidget:onSetDimensions()
    return self:_schedule_dimension_refresh()
end
function HomeWidget:_close_rotation_transients()
    local stack = UIManager._window_stack or {}
    for index = #stack, 1, -1 do
        local widget = stack[index] and stack[index].widget or nil
        if widget and widget ~= self and widget._xread_transient == true
            and widget.name ~= "xread_full_shelf"
            and UIManager:isWidgetShown(widget) then
            Cards.guard(UIManager.close, UIManager, widget)
        end
    end
end
function HomeWidget:_capture_pending_dimensions()
    self._pending_screen_w=Screen:getWidth()
    self._pending_screen_h=Screen:getHeight()
    self._pending_rotation=Screen.getRotationMode and Screen:getRotationMode() or nil
    self._pending_dimension_refresh=true
    return true
end
function HomeWidget:_commit_pending_dimensions(force_rebuild)
    local sw,sh=Screen:getWidth(),Screen:getHeight()
    local rotation=Screen.getRotationMode and Screen:getRotationMode() or nil
    self._pending_screen_w,self._pending_screen_h=sw,sh
    self._pending_rotation=rotation
    local changed=force_rebuild==true or sw~=self._last_screen_w or sh~=self._last_screen_h
        or rotation~=self._last_rotation
    self._pending_dimension_refresh=false
    if not changed then return false end
    self:_close_rotation_transients()
    self:_clear_inactive_section_cache()
    self:_rebuild()
    return true
end
function HomeWidget:_schedule_dimension_refresh()
    self._dimension_refresh_generation = (tonumber(self._dimension_refresh_generation) or 0) + 1
    local generation = self._dimension_refresh_generation
    if self._dimension_refresh_task then
        Timer.cancel(Timer.key_for(self, "dimension"))
        self._dimension_refresh_task=nil
    end
    self:_capture_pending_dimensions()
    -- Parked Home and the lock-screen path must stay completely passive. The
    -- latest geometry is applied once, immediately before Home becomes active.
    if self._miu_input_suspended==true or self._miu_device_suspended==true then
        return true
    end
    local last_w,last_h,last_rotation,stable,attempts=nil,nil,nil,0,0
    local task
    task=function()
        if self._dimension_refresh_task~=task
            or generation ~= self._dimension_refresh_generation then return end
        if self._miu_input_suspended==true or self._miu_device_suspended==true then
            self._dimension_refresh_task=nil
            self:_capture_pending_dimensions()
            return
        end
        attempts=attempts+1
        local sw,sh=Screen:getWidth(),Screen:getHeight()
        local rotation=Screen.getRotationMode and Screen:getRotationMode() or nil
        if sw==last_w and sh==last_h and rotation==last_rotation then
            stable=stable+1
        else
            last_w,last_h,last_rotation,stable=sw,sh,rotation,0
        end
        if stable<2 and attempts<8 then
            Timer.after(Timer.key_for(self, "dimension"), .12, task, self._lifecycle_scope)
            return
        end
        self._dimension_refresh_task=nil
        local changed=self:_commit_pending_dimensions(false)
        if changed then Repaint.setDirty(self, Repaint.full_mode()) end
        logger.info("[XRead][Rotation] home committed",
            "samples=",tostring(attempts),"changed=",tostring(changed),
            "size=",tostring(sw).."x"..tostring(sh),"rotation=",tostring(rotation))
    end
    self._dimension_refresh_task=task
    Timer.after(Timer.key_for(self, "dimension"), .30, task, self._lifecycle_scope)
    return true
end
function HomeWidget:onScreenResize() return self:_schedule_dimension_refresh() end
function HomeWidget:onRotation() return self:_schedule_dimension_refresh() end
function HomeWidget:onCloseWidget()
    self._miu_closed = true
    local LC = package.loaded["xread.core.lifecycle"]
    if LC and self._lifecycle_scope then LC.close(self._lifecycle_scope, "home_close") end
    self._dimension_refresh_generation=(tonumber(self._dimension_refresh_generation) or 0)+1
    if self._dimension_refresh_task then Timer.cancel(Timer.key_for(self, "dimension")); self._dimension_refresh_task=nil end
    -- 补刷任务本身由 Repaint.debounce 排期，撤销同样走 Repaint（0.6.266）
    self._section_clean_refresh_task=nil
    Repaint.cancel("home.clean." .. tostring(self))
    if self._miu_occluded_dirty_task then Timer.cancel(Timer.key_for(self, "occluded")); self._miu_occluded_dirty_task=nil end
    self:_clear_inactive_section_cache()
    if live_widget == self then live_widget = nil end
    if self.opts and self.opts.on_close then Cards.guard(self.opts.on_close, self) end
end
local HomeView = {}
local function stacked_home_widgets()
    local rows = {}
    for _, window in ipairs(UIManager._window_stack or {}) do
        local widget = window and window.widget or nil
        if widget and widget.name == "xread_home" and not widget._miu_closed then rows[#rows + 1] = widget end
    end
    return rows
end
function HomeView.prune_duplicates()
    local rows = stacked_home_widgets()
    if #rows == 0 then
        if live_widget and (live_widget._miu_closed or not UIManager:isWidgetShown(live_widget)) then live_widget = nil end
        return 0
    end
    local keep = nil
    if live_widget and not live_widget._miu_closed and UIManager:isWidgetShown(live_widget) then keep = live_widget end
    if not keep then keep = rows[#rows]; live_widget = keep end
    local closed = 0
    for _, widget in ipairs(rows) do
        if widget ~= keep then
            widget._miu_superseded = true
            widget._miu_suppress_restore = true
            Cards.guard(UIManager.close, UIManager, widget)
            closed = closed + 1
        end
    end
    if closed > 0 then logger.warn("[XRead][Home] duplicate roots removed", tostring(closed)) end
    return closed
end
function HomeView.current() return live_widget end
function HomeView.is_shown()
    HomeView.prune_duplicates()
    return live_widget and not live_widget._miu_closed and UIManager:isWidgetShown(live_widget)
end
function HomeView.is_parked()
    return HomeView.is_shown() and live_widget._miu_input_suspended==true
end
-- Keep the rendered home in UIManager's stack while ReaderUI owns the screen.
-- This avoids briefly exposing FileManager during open/close, while disabling
-- all home input prevents the stale gesture-zone issue seen in older builds.
function HomeView.park()
    if not HomeView.is_shown() then return false end
    live_widget._miu_input_suspended=true
    live_widget._miu_resume_interaction_callback=nil
    live_widget._miu_resume_waiting_interaction=false
    live_widget._section_clean_refresh_task=nil
    Repaint.cancel("home.clean." .. tostring(live_widget))
    -- Reader keeps only the currently visible lightweight shell. Inactive
    -- rendered section layers (and their cover surfaces) are released here.
    if type(live_widget._clear_inactive_section_cache)=="function" then live_widget:_clear_inactive_section_cache() end
    logger.info("[XRead][HomeShell] parked light","active_section=",tostring(live_widget.opts and live_widget.opts.section_cache_key or ""))
    return true
end
function HomeView.suspend()
    if not HomeView.is_shown() then return false end
    live_widget._miu_device_suspended=true
    live_widget._dimension_refresh_generation=(tonumber(live_widget._dimension_refresh_generation) or 0)+1
    if live_widget._dimension_refresh_task then
        Timer.cancel(Timer.key_for(live_widget, "dimension"))
        live_widget._dimension_refresh_task=nil
    end
    live_widget:_capture_pending_dimensions()
    return true
end
function HomeView.unpark(skip_dirty,opts)
    if not HomeView.is_shown() then return false end
    opts=type(opts)=="table" and opts or {}
    if type(live_widget.ensureLifecycleScope)=="function" then live_widget:ensureLifecycleScope() end
    live_widget._miu_device_suspended=false
    local rebuilt=live_widget:_commit_pending_dimensions(false)
    live_widget._miu_input_suspended=false
    if type(opts.on_interaction)=="function" then
        live_widget._miu_resume_interaction_callback=opts.on_interaction
        live_widget._miu_resume_waiting_interaction=true
        live_widget._miu_last_interaction_at=0
    end
    if live_widget._metrics_cache then live_widget:_register_top_swipe(live_widget._metrics_cache) end
    -- 0.8.8：e-ink 回首页夜间/昼夜切换走 full 清残影，日间维持非闪 [partial]；模拟器仍 ui。
    -- 0.8.95：首页切换的夜间 full 走 Repaint.home_set_dirty 放行真实全刷一次。
    local mode = Repaint.home_transition_mode()
    if skip_dirty~=true then Repaint.home_set_dirty(live_widget, nil, mode)
    elseif rebuilt then Repaint.home_set_dirty(live_widget, nil, mode) end
    Cards.guard(function() logger.info("[XRead][HomePaint] mode=" .. mode .. " rebuilt=" .. tostring(rebuilt)) end)
    return true
end
-- FileManager is recreated after ReaderUI closes so KOReader's docless plugins (including Gesture Manager) remain alive beneath XRead. Move the already-built home above that native base without closing/rebuilding it.
function HomeWidget:raise_window(skip_dirty)
    if self._miu_closed or not UIManager:isWidgetShown(self) then return false end
    local stack = UIManager._window_stack or {}
    local window, index
    for i = #stack, 1, -1 do
        if stack[i] and stack[i].widget == self then window, index = stack[i], i; break end
    end
    if not window then return false end
    table.remove(stack, index)
    local insert_at = 1
    for i = #stack, 0, -1 do
        local top = stack[i]
        if top and top.widget and top.widget.toast then
        elseif not top or not top.widget or not top.widget.modal then
            insert_at = i + 1; break
        end
    end
    table.insert(stack, insert_at, window)
    if skip_dirty~=true then Repaint.setDirty(self, "ui") end
    return true
end
function HomeView.raise(skip_dirty)
    HomeView.prune_duplicates()
    if live_widget and not live_widget._miu_closed and UIManager:isWidgetShown(live_widget) then
        return live_widget:raise_window(skip_dirty)
    end
    return false
end
function HomeView.resume(opts)
    if not HomeView.is_shown() then return false end
    opts=opts or {}
    if type(live_widget.ensureLifecycleScope)=="function" then live_widget:ensureLifecycleScope() end
    live_widget._miu_device_suspended=false
    local rebuilt=live_widget:_commit_pending_dimensions(opts.rebuild_visual==true)
    live_widget._miu_input_suspended=false
    live_widget._miu_resume_interaction_callback=opts.on_interaction
    live_widget._miu_resume_waiting_interaction=true
    live_widget._miu_last_interaction_at=0
    if live_widget._metrics_cache then live_widget:_register_top_swipe(live_widget._metrics_cache) end
    -- Resume never reorders UIManager._window_stack. If the long-sleep visual
    -- geometry is stale, rebuild this existing widget in place and repaint it.
    Repaint.home_set_dirty(live_widget)
    return true
end
function HomeView.close(full_refresh)
    HomeView.prune_duplicates()
    if live_widget and not live_widget._miu_closed then UIManager:close(live_widget) end
    live_widget = nil
    if full_refresh == true then
        local mode = Repaint.full_mode()
        Timer.after("home.view.close_full", .04, function()
            if UIManager._exit_code == nil then Repaint.setDirty("all", mode) end
        end, Timer.app_scope())
    end
end
function HomeView.refresh(kind)
    if not HomeView.is_shown() then return false end
    local ok, err = Cards.guard(live_widget.update, live_widget, live_widget.opts or {}, kind or "content")
    if not ok then logger.warn("[XRead][Home] refresh failed", tostring(err)); return false end
    return true
end
function HomeView.update_header(fields)
    if not HomeView.is_shown() or not live_widget.updateHeader then return false end
    local ok, updated = Cards.guard(live_widget.updateHeader, live_widget, fields or {})
    if not ok then logger.warn("[XRead][Home] header update failed", tostring(updated)); return false end
    return updated~=false
end
function HomeView.update_time(text)
    if not HomeView.is_shown() or not live_widget.updateDashboard then return false end
    local ok, updated = Cards.guard(live_widget.updateDashboard, live_widget, {clock_text=tostring(text or "--:--")})
    if not ok then logger.warn("[XRead][Home] clock update failed", tostring(updated)); return false end
    return updated~=false
end
function HomeView.update_dashboard(fields)
    if not HomeView.is_shown() or not live_widget.updateDashboard then return false end
    local ok, updated = Cards.guard(live_widget.updateDashboard, live_widget, fields or {})
    if not ok then logger.warn("[XRead][Home] dashboard update failed", tostring(updated)); return false end
    return updated~=false
end
function HomeView.update_section(opts)
    if not HomeView.is_shown() or not live_widget.updateSection then return false end
    local ok, err = Cards.guard(live_widget.updateSection, live_widget, opts or {})
    if not ok then logger.warn("[XRead][Home] section update failed", tostring(err)); return false end
    return true
end
function HomeView.shelf_thumbnail_size(oversample)
    if HomeView.is_shown() and live_widget then
        local slots=type(live_widget._section_book_slots)=="table" and live_widget._section_book_slots or {}
        for _,slot in pairs(slots) do
            if slot and tonumber(slot.w) and tonumber(slot.h) then
                return Cards.shelf_cover_target_size(slot.w,slot.h,oversample)
            end
        end
    end
    -- Conservative 4-column fallback used before the first shelf slots exist.
    local sw,sh=Screen:getWidth(),Screen:getHeight()
    local card_w=math.max(1,math.floor(sw/4))
    local card_h=math.max(1,math.floor(sh*.30))
    return Cards.shelf_cover_target_size(card_w,card_h,oversample)
end
function HomeView.update_book(book_id)
    if not HomeView.is_shown() or not live_widget.updateBook then return false end
    local ok, updated = Cards.guard(live_widget.updateBook, live_widget, book_id)
    if not ok then logger.warn("[XRead][Home] book update failed", tostring(updated)); return false end
    return updated==true
end
function HomeView.update_hero(hero)
    if not HomeView.is_shown() or not live_widget.updateHero then return false end
    local ok, updated = Cards.guard(live_widget.updateHero, live_widget, hero)
    if not ok then logger.warn("[XRead][Home] hero update failed", tostring(updated)); return false end
    return updated~=false
end
function HomeView.show(opts, refresh_kind)
    opts = opts or {}
    HomeView.prune_duplicates()
    if HomeView.is_shown() then
        local ok, err = Cards.guard(live_widget.update, live_widget, opts, refresh_kind)
        if ok then return live_widget end
        logger.warn("[XRead][Home] in-place update failed", tostring(err))
    end
    if live_widget and not live_widget._miu_closed then
        live_widget._miu_superseded = true
        live_widget._miu_suppress_restore = true
        UIManager:close(live_widget)
    end
    local ok, widget = Cards.guard(HomeWidget.new, HomeWidget, {opts = opts})
    if not ok or not widget then
        logger.err("[XRead][Home] build failed", tostring(widget))
        return nil, tostring(widget)
    end
    home_generation = home_generation + 1
    widget._miu_home_generation = home_generation
    widget._miu_resume_interaction_callback=opts.on_interaction
    widget._miu_resume_waiting_interaction=false
    live_widget = widget
    -- 强制时才按强制波形上屏，用来出三档对照基线。
    local show_mode = Repaint.home_show(widget, opts.refresh_mode, widget.dimen)
    Cards.guard(function()
        logger.info("[XRead][HomePaint] mode=" .. show_mode .. " gen=" .. tostring(home_generation))
    end)
    HomeView.prune_duplicates()
    return widget
end
-- 0.6.282：events层装配（模块函数挂回 HomeWidget）
HomeWidget._notify_resume_interaction = Events._notify_resume_interaction
HomeWidget.handleEvent = Events.handleEvent
HomeWidget._register_top_swipe = Events._register_top_swipe
HomeWidget._open_quick_panel_from_gesture = Events._open_quick_panel_from_gesture
HomeWidget.onHomeQuickPanelSwipe = Events.onHomeQuickPanelSwipe
HomeWidget.onHomeQuickPanelPanRelease = Events.onHomeQuickPanelPanRelease
HomeWidget.onHomeShelfSwipe = Events.onHomeShelfSwipe
-- 0.6.282：layout层装配（模块函数挂回 HomeWidget）
HomeWidget._add = Layout._add
HomeWidget._metrics = Layout._metrics
HomeWidget._build_header = Layout._build_header
HomeWidget._build_dashboard = Layout._build_dashboard
HomeWidget._grid_geometry = Layout._grid_geometry
HomeWidget._render_grid = Layout._render_grid
HomeWidget._build_landscape_sections = Layout._build_landscape_sections
HomeWidget._portrait_hero_height = Layout._portrait_hero_height
HomeWidget._build_portrait_hero = Layout._build_portrait_hero
HomeWidget._build_sections = Layout._build_sections
HomeWidget._section_cache_id = Layout._section_cache_id
HomeWidget._clear_inactive_section_cache = Layout._clear_inactive_section_cache
HomeWidget._remember_section_layer = Layout._remember_section_layer
return HomeView
