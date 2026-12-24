local Safe = require("xread.core.err").scope("readertoolbar"); local Err = require("xread.core.err"); local logger = require("logger")
local Blitbuffer = require("ffi/blitbuffer"); local Device = require("device")
local GestureRange = require("ui/gesturerange"); local InputContainer = require("ui/widget/container/inputcontainer")
local UIManager = require("ui/uimanager"); local Timer = require("xread.core.timer")
local DialogTransition = require("xread.uikit.dialog_transition"); local Tokens = require("xread.uikit.tokens")
local CenterContainer = require("ui/widget/container/centercontainer"); local Geom = require("ui/geometry"); local LineWidget = require("ui/widget/linewidget")
local Prims = require("xread.uikit.ui_primitives"); local Ui = require("xread.uikit.ui_components"); local UiScale = require("xread.uikit.ui_scale")
local HeaderSpec = require("xread.uikit.header_spec"); local IconRegistry = require("xread.uikit.icon_registry"); local HeaderLayout = require("xread.uikit.home_header_layout")
local U = require("xread.uikit.util"); local Repaint = require("xread.uikit.repaint"); local Overlay = require("xread.uikit.overlay")
local Skin = {}
-- 定尺框的实现在 ui_primitives 里，和首页/书架共用；这里只有一处差别：
-- 正文侧默认填白底（首页那两版默认留空让底层可见），所以补一次默认值。
local function fixed_frame(width, height, options, content)
    options = options or {}
    return Prims.frame(width, height, {
        bordersize = options.bordersize,
        padding = options.padding,
        radius = options.radius,
        background = options.background or Blitbuffer.COLOR_WHITE,
        color = options.color,
    }, content)
end
function Skin.frame(width, height, options, content)
    return fixed_frame(width, height, options, content)
end
function Skin.paper(width, height, options, content)
    options = options or {}
    -- Clean e-ink frame: regular border only, no decorative corner marks.
    local safe = math.max(UiScale.line("thin"), UiScale.dp(2, 2, 4))
    local frame_w = math.max(1, width - safe * 2)
    local frame_h = math.max(1, height - safe * 2)
    return CenterContainer:new{
        dimen = Geom:new{w = width, h = height},
        fixed_frame(frame_w, frame_h, {
            bordersize = options.bordersize or UiScale.line("thick"),
            padding = options.padding or 0,
            radius = options.radius or UiScale.radius(9, 6, 14),
            background = options.background or Blitbuffer.COLOR_WHITE,
            color = options.color or Blitbuffer.COLOR_DARK_GRAY,
        }, content),
    }
end
function Skin.divider(width, color, thickness)
    return LineWidget:new{
        background = color or Blitbuffer.COLOR_GRAY,
        dimen = Geom:new{w = math.max(1, width), h = math.max(1, thickness or UiScale.line("thin"))},
    }
end
function Skin.expand_region(region, amount)
    if not region then return nil end
    amount = math.max(UiScale.line("thick"), tonumber(amount) or UiScale.dp(3, 2, 5))
    local x = math.max(0, (tonumber(region.x) or 0) - amount)
    local y = math.max(0, (tonumber(region.y) or 0) - amount)
    local right = math.min(Device and Device.screen and Device.screen:getWidth() or ((tonumber(region.x) or 0) + (tonumber(region.w) or 1)),
        (tonumber(region.x) or 0) + (tonumber(region.w) or 1) + amount)
    local bottom = math.min(Device and Device.screen and Device.screen:getHeight() or ((tonumber(region.y) or 0) + (tonumber(region.h) or 1)),
        (tonumber(region.y) or 0) + (tonumber(region.h) or 1) + amount)
    return Geom:new{x = x, y = y, w = math.max(1, right - x), h = math.max(1, bottom - y)}
end
function Skin.dp(value, minimum, maximum)
    return UiScale.dp(value, minimum, maximum)
end
function Skin.radius(value, minimum, maximum)
    return UiScale.radius(value, minimum, maximum)
end
function Skin.line(kind)
    return UiScale.line(kind or "thin")
end
function Skin.face(name, nominal, maximum, minimum)
    return UiScale.face(name, nominal, maximum, minimum)
end
local Screen = Device.screen
local live_toolbar
local function close_transient_modals(except)
    DialogTransition.cancel_pending()
    local closed = 0
    local seen = {}
    local stack = UIManager._window_stack or {}
    for index = #stack, 1, -1 do
        local window = stack[index]
        local widget = window and window.widget or nil
        if widget and widget ~= except and not seen[widget]
            and widget._xread_modal_surface == true
            and widget._xread_recovery_surface ~= true
            and UIManager:isWidgetShown(widget) then
            seen[widget] = true
            local ok, err
            if type(widget._close) == "function" then
                ok, err = Safe.safe(widget._close, widget, nil, true)
            else
                ok, err = Safe.safe(UIManager.close, UIManager, widget)
            end
            if ok then
                closed = closed + 1
            else
                logger.warn("[XRead][TransientGuard] close failed", tostring(widget.name or "widget"), tostring(err))
            end
        end
    end
    return closed
end
local Toolbar = InputContainer:extend{
    name = "xread_reader_toolbar",
    _xread_owned = true,
    _xread_transient = true,
    _xread_modal_surface = true,
    -- Full-screen gesture capture, partial opaque ink frame.
    covers_fullscreen = false,
    stop_events_propagation = true,
    opts = nil,
    closed = false,
    pending_action = nil,
    action_locked = false,
}
function Toolbar:handleEvent(event) return InputContainer.handleEvent(self, event) end
function Toolbar:_close(action, cancel_pending)
    if cancel_pending then
        self.pending_action = nil
    elseif action and not self.pending_action then
        self.pending_action = action
    end
    if self.closed then return true end
    self.closed = true
    Overlay.close(self, { channel = "toolbar" })
    return true
end
function Toolbar:_activate(action, label, direct)
    if self.closed or self.action_locked or self._controls_ready~=true then return true end
    self.action_locked = true
    if label == "目录" then self._xread_cover_action = true end
    logger.info("[XRead][ReaderToolbar] tapped", tostring(label or "unknown"))
    -- direct=true（首页、设置类面板）先以 repaint=false 摘面板并跳过 after_close；冻屏执行 action，再 resume 一次整体上屏。
    if direct == true and type(action) == "function" then
        self.pending_action = nil
        self.closed = true
        self._xread_skip_transition = true
        DialogTransition.cancel_pending(); Repaint.cancel_paint("dialog.restore")
        if live_toolbar == self then live_toolbar = nil end
        -- 首页直返：动作前先取一次模式。showHome 内部会消耗一次昼夜变化判定，
        -- 若动作后再取会退化成 [partial]，夜间首次回首页就会整屏残留/残缺。
        local resume_mode = (direct == true and label == "首页")
            and Repaint.home_transition_mode() or nil
        -- 夜间稳态的 [partial] 整屏重绘在墨水屏上会漏绘灰阶，首页出现残缺；夜间直返升级 full 保证整页落盘。
        if resume_mode and resume_mode ~= "ui" and resume_mode ~= "full" then
            local ok_n, night = Err.safe("ui", "reader_toolbar.night_check", nil, function()
                local D = require("device")
                return D and D.screen and D.screen.night_mode == true
            end)
            if ok_n and night then resume_mode = Repaint.full_mode() end
        end
        local freeze_gen = Repaint.suspend_render(3)
        Overlay.close(self, { channel = "toolbar", repaint = false })
        local ok, err = Err.safe("ui", "reader_toolbar.home_direct",
            { label = tostring(label or "unknown") }, action)
        if not ok then
            logger.warn("[XRead][ReaderToolbar] direct action failed",
                tostring(label or "unknown"), tostring(err))
        end
        if freeze_gen then
            Err.safe("ui", "reader_toolbar.resume_direct", nil,
                function() Repaint.resume_render(freeze_gen, resume_mode) end)
        else
            Err.safe("ui", "reader_toolbar.commit_direct", nil,
                function() Repaint.commit() end)
        end
        return true
    end
    return self:_close(action)
end
function Toolbar:_activate_hold(action, label)
    if self.closed or self.action_locked or self._controls_ready~=true then return true end
    self.action_locked = true
    logger.info("[XRead][ReaderToolbar] held", tostring(label or "unknown"))
    return self:_close(action)
end
function Toolbar:_inline(action, label, value_widget, suffix)
    if self.closed or self._controls_ready~=true or type(action) ~= "function" then return true end
    local ok, result = Safe.safe(action)
    if not ok then
        logger.warn("[XRead][ReaderToolbar] inline action failed", tostring(label or "unknown"), tostring(result))
        return true
    end
    if result ~= false and value_widget and type(value_widget.setText) == "function" and result ~= nil then
        value_widget:setText(tostring(result) .. tostring(suffix or ""))
    end
    Repaint.setDirty(self, function() return "ui", Skin.expand_region(self.panel_dimen, Skin.dp(2, 2, 3)) end)
    return true
end
local Content = require("xread.uikit.reader_toolbar_content").setup{ Safe = Safe, Skin = Skin, Tokens = Tokens, Prims = Prims, Ui = Ui, UiScale = UiScale,
    U = U, Repaint = Repaint, HeaderSpec = HeaderSpec, IconRegistry = IconRegistry, HeaderLayout = HeaderLayout,
    Screen = Screen, LightControlModule = require("xread.uikit.reader_light_control") }
for name, fn in pairs(Content) do if type(fn) == "function" then Toolbar[name] = fn end end
function Toolbar:_signature(opts)
    opts=type(opts)=="table" and opts or {}
    return table.concat({
        opts.frontlight and "f1" or "f0",
        opts.warmth and "w1" or "w0",
        (type(opts.header)=="table" and opts.header.bluetooth_visible==true) and "bt1" or "bt0",
        tostring(#(type(opts.actions)=="table" and opts.actions or {})),
        tostring(#(type(opts.device_actions)=="table" and opts.device_actions or {})),
        tostring(Screen:getWidth()),tostring(Screen:getHeight()),
        tostring(UiScale.getDisplayMode and UiScale.getDisplayMode() or "standard"),
        tostring(UiScale.getFontName and UiScale.getFontName() or ""),
    },"|")
end
local function set_ref(ref,value,formatter)
    if not (ref and type(ref.setText)=="function") then return false end
    local text=type(formatter)=="function" and formatter(value) or tostring(value or "")
    if tostring(ref.text or "")==text then return false end
    ref:setText(text)
    return true
end
function Toolbar:refreshFrontlightState()
    local changed=false
    for _,key in ipairs({"frontlight","warmth"}) do
        local setting=type(self.opts[key])=="table" and self.opts[key] or nil
        local slider=self._sliders and self._sliders[key] or nil
        if setting and slider and type(setting.get_value)=="function" then
            local ok,value=Safe.safe(setting.get_value)
            if ok and tonumber(value) then
                slider:setValue(tonumber(value),false)
                changed=true
            end
        end
    end
    if changed and self.panel_dimen then
        Repaint.setDirty(self,function() return "ui",Skin.expand_region(self.panel_dimen,Skin.dp(2,2,3)) end)
    end
    return changed
end
function Toolbar:updateFromOptions(opts)
    opts=type(opts)=="table" and opts or {}
    if self:_signature(opts)~=self._layout_signature then return false end
    self.opts=opts
    self.closed=false
    self.action_locked=false
    self._controls_ready=false
    Timer.next_tick(function() if not self.closed and live_toolbar==self then self._controls_ready=true end end)
    self.pending_action=nil
    local header=type(opts.header)=="table" and opts.header or {}
    local text_changed=false
    text_changed=set_ref(self._text_refs.bluetooth,header.bluetooth_label or "蓝牙",self._text_formatters.bluetooth) or text_changed
    text_changed=set_ref(self._text_refs.sync,header.sync_label or "同步",self._text_formatters.sync) or text_changed
    text_changed=set_ref(self._text_refs.time,header.time_label or "") or text_changed
    text_changed=set_ref(self._text_refs.battery,header.battery_label or "") or text_changed
    local icon_changed=false
    local icon_refs=type(self._icon_refs)=="table" and self._icon_refs or {}
    local battery_ref=icon_refs.battery
    if battery_ref and battery_ref.widget then
        local key=IconRegistry.batteryKey(header.battery_label or "")
        if key~=battery_ref.key then
            if Ui.set_icon(battery_ref.widget,key,battery_ref.size,{
                face=Tokens.tf("toolbar.title"),
                fgcolor=battery_ref.enabled~=false and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_GRAY,
            }) then
                battery_ref.key=key
                icon_changed=true
            end
        end
    end
    text_changed=set_ref(self._text_refs.home,header.home_label or "首页") or text_changed
    text_changed=set_ref(self._text_refs.nickname,header.nickname_label or "",self._text_formatters.nickname) or text_changed
    text_changed=set_ref(self._text_refs.more,header.more_label or "更多") or text_changed
    text_changed=set_ref(self._text_refs.title,header.title or "正在阅读") or text_changed
    text_changed=set_ref(self._text_refs.chapter,header.chapter_label or "☰ 目录") or text_changed
    text_changed=set_ref(self._text_refs.location,header.location_label or "当前阅读位置") or text_changed
    local progress=tostring(header.progress_label or "")
    text_changed=set_ref(self._text_refs.progress,progress) or text_changed
    local typeset=type(opts.typeset)=="table" and opts.typeset or {}
    text_changed=set_ref(self._text_refs.font_value,typeset.font and typeset.font.value or "") or text_changed
    text_changed=set_ref(self._text_refs.spacing_value,typeset.spacing and typeset.spacing.value or "") or text_changed
    if self._sliders.frontlight and opts.frontlight then
        self._sliders.frontlight.value=tonumber(opts.frontlight.value) or self._sliders.frontlight.value
        if self._sliders.frontlight.value_widget then
            self._sliders.frontlight.value_widget:setText(tostring(math.floor(self._sliders.frontlight.value+.5)))
        end
    end
    if self._sliders.warmth and opts.warmth then
        self._sliders.warmth.value=tonumber(opts.warmth.value) or self._sliders.warmth.value
        if self._sliders.warmth.value_widget then
            self._sliders.warmth.value_widget:setText(tostring(math.floor(self._sliders.warmth.value+.5)))
        end
    end
    if (icon_changed or text_changed) and self.panel_dimen then
        Repaint.setDirty(self,function() return "ui",Skin.expand_region(self.panel_dimen,Skin.dp(2,2,3)) end)
    end
    return true
end
function Toolbar:init()
    self.opts = self.opts or {}
    self.action_locked = false
    self._controls_ready=false
    self._text_refs={}
    self._text_formatters={}
    self._icon_refs={}
    self._sliders={}
    self._layout_signature=self:_signature(self.opts)
    self:_build_content()
    self.ges_events = {
        TapDismiss = {GestureRange:new{ges = "tap", range = self.dimen}},
        SwipeDismiss = {GestureRange:new{ges = "swipe", range = self.dimen}},
    }
    if Device:hasKeys() and Device.input and Device.input.group and Device.input.group.Back then
        self.key_events = {Close = {{Device.input.group.Back}}}
    end
end
function Toolbar:onTapDismiss(_, ges)
    -- 中部连点呼面板时，第一下把面板放进窗口栈，第二下（往往 <0.3s）会落到
    -- 本 widget 的 TapDismiss 上，把刚开的面板立刻关掉：真机手感就是
    -- 「点中部面板闪一下/要连点好几次才出来，不跟手」。
    -- 用 scheduleIn 计时（真实时间），不用 os.clock（LuaJIT 下是 CPU 时间，空闲时几乎不走）。
    if self._swallow_dismiss then return true end
    local pos = ges and ges.pos
    if pos and (pos.y < 0 or pos.y > self.panel_h or pos.x < 0 or pos.x > self.panel_dimen.w) then
        logger.info("[XRead][ReaderToolbar] dismiss tap", "x=" .. tostring(pos.x), "y=" .. tostring(pos.y), "panel_h=" .. tostring(self.panel_h))
        return self:_close()
    end
    return true
end
function Toolbar:onSwipeDismiss(_, ges)
    if ges and ges.direction == "north" then return self:_close() end
    return false
end
function Toolbar:onClose() return self:_close() end
function Toolbar:onShow()
    self._controls_ready=false
    self._swallow_dismiss=true
    Timer.after(Timer.key_for(self, "swallow_dismiss"), 0.6, function()
        if not self.closed then self._swallow_dismiss=false end
    end)
    Timer.next_tick(function()
        if not self.closed and live_toolbar==self then self._controls_ready=true end
    end)
    Repaint.setDirty(self, function() return "ui", Skin.expand_region(self.panel_dimen, Skin.dp(2, 2, 3)) end)
end
function Toolbar:onCloseWidget()
    local region = self.panel_dimen and Skin.expand_region(self.panel_dimen, Skin.dp(2, 2, 3)) or nil
    local action = self.pending_action
    self.pending_action = nil
    self.closed = true
    if live_toolbar == self then live_toolbar = nil end
    if self._xread_skip_transition then
        self._xread_skip_transition = nil
        return
    end
    DialogTransition.after_close(region, action, "ReaderToolbar", self._night_dark and Repaint.night_panel_mode() or nil, self._xread_cover_action == true)
end
local M = {}
function M.close()
    if live_toolbar and not live_toolbar.closed then live_toolbar:_close(nil, true) end
    live_toolbar = nil
end
function M.isOpen()
    return (live_toolbar and not live_toolbar.closed) and true or false
end
function M.refreshFrontlight()
    if live_toolbar and not live_toolbar.closed and type(live_toolbar.refreshFrontlightState)=="function" then
        return live_toolbar:refreshFrontlightState()
    end
    return false
end
-- 换书/切书源后同步标题：面板还开着时，用最新的 header 原地刷新文本，
-- 不必关掉再重建（重建会让用户觉得工具栏闪了一下）。签名不变时只更新文字。
function M.refreshHeader(header)
    if not (live_toolbar and not live_toolbar.closed and type(live_toolbar.updateFromOptions)=="function") then
        return false
    end
    local opts = live_toolbar.opts or {}
    local merged = {}
    for k, v in pairs(opts) do merged[k] = v end
    local h = {}
    for k, v in pairs(type(opts.header) == "table" and opts.header or {}) do h[k] = v end
    for k, v in pairs(type(header) == "table" and header or {}) do h[k] = v end
    merged.header = h
    local ok = Safe.safe(live_toolbar.updateFromOptions, live_toolbar, merged)
    return ok and true or false
end
function M.invalidate()
    M.close()
    return true
end
function M.prepare(opts,key)
    -- Keep prewarm side-effect free: validate data only, never retain a Widget.
    opts=opts or {}
    key=tostring(key or "reader")
    return true,nil
end
function M.show(opts,key)
    close_transient_modals()
    local started=os.clock()
    M.close()
    key=tostring(key or "reader")
    local ok,toolbar=Safe.safe(Toolbar.new,Toolbar,{opts=opts or {}})
    if not ok or not toolbar then return nil,tostring(toolbar) end
    local built=os.clock()
    toolbar.cache_key=key
    toolbar.closed=false
    live_toolbar=toolbar
    -- 日间先用 fast（A2）抢首帧、0.45s 后用 ui 精修；夜间直接走 panel_mode（e-ink 为
    -- flashpartial）非闪刷新：REAGL 夜间走 GL16_INV 全幅更新，既能清残影又不会黑→白→黑闪。
    local night_dark = (opts and opts.night_dark == true) or false
    toolbar._night_dark = night_dark
    local rt = night_dark and Repaint.night_panel_mode() or tostring((opts or {}).refresh or "fast")
    local shown,show_err=Safe.safe(Overlay.show, toolbar, {
        channel = "toolbar",
        commit = false,
        show_mode = rt,
        repaint_mode = night_dark and rt or nil,
        show_dimen = toolbar.panel_dimen,
    })
    if not shown then
        live_toolbar=nil
        return nil,tostring(show_err or "show failed")
    end
    logger.info("[XRead][ReaderToolbar] build timing",
        "reused=", "false",
        "build_ms=",tostring(math.floor((built-started)*1000+.5)),
        "submit_ms=",tostring(math.floor((os.clock()-built)*1000+.5)))
    return toolbar
end
return M
