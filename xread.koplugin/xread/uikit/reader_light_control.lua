-- xread.koplugin/xread/uikit/reader_light_control.lua
-- 0.8.53：从 reader_toolbar 拆出的亮度滑条与控件构造；内部依赖由 setup 注入，零内部 require。
local Blitbuffer = require("ffi/blitbuffer"); local CenterContainer = require("ui/widget/container/centercontainer"); local Device = require("device")
local Geom = require("ui/geometry"); local GestureRange = require("ui/gesturerange"); local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan"); local InputContainer = require("ui/widget/container/inputcontainer"); local TextWidget = require("ui/widget/textwidget"); local logger = require("logger")
local M = {}
local Safe, Skin, Tokens, Ui, U, Repaint, TapBox, icon_box, OffsetContainer
function M.setup(deps)
    deps = deps or {}; Safe, Skin, Tokens, Ui, U, Repaint, TapBox, icon_box, OffsetContainer = deps.Safe, deps.Skin, deps.Tokens, deps.Ui, deps.U, deps.Repaint, deps.TapBox, deps.icon_box, deps.OffsetContainer
    return M
end
local Screen = Device.screen
local function circle_icon_button(icon, width, height, enabled, align)
    local circle = math.min(Skin.dp(36, 31, 46), math.floor(height * .78), math.floor(width * .78))
    local frame = Skin.frame(circle, circle, {
        bordersize = Skin.line("thin"), padding = 0, radius = math.floor(circle / 2),
        background = Blitbuffer.COLOR_WHITE,
        color = enabled ~= false and Blitbuffer.COLOR_GRAY or (Blitbuffer.COLOR_LIGHT_GRAY or Blitbuffer.COLOR_GRAY),
    }, icon_box(icon, circle, circle, enabled, math.floor(circle * .60)))
    -- 让它的可见右边缘 = 上下图标行末格图标的可见右边缘）。默认仍居中。
    if align == "right" then
        return Ui.align(frame, width, height, "right", "center")
    elseif align == "left" then
        return Ui.align(frame, width, height, "left", "center")
    end
    return CenterContainer:new{dimen = Geom:new{w = width, h = height}, frame}
end
local SliderBar = InputContainer:extend{
    dimen = nil,
    min = 0,
    max = 100,
    value = 0,
    track_w = 1,
    owner = nil,
    on_change = nil,
    value_widget = nil,
    value_suffix = "",
    last_refresh = 0,
    enabled = true,
}
function SliderBar:init()
    self.dimen = self.dimen or Geom:new{w = 1, h = 1}
    self.min = tonumber(self.min) or 0
    self.max = tonumber(self.max) or 100
    if self.max <= self.min then self.max = self.min + 1 end
    self.value = math.max(self.min, math.min(self.max, tonumber(self.value) or self.min))
    self.slide_dimen = Geom:new{x = 0, y = 0, w = math.max(1, self.track_w), h = self.dimen.h}
    self.ges_events = {
        TapSlide = {GestureRange:new{ges = "tap", range = self.slide_dimen}},
        PanSlide = {GestureRange:new{ges = "pan", range = self.slide_dimen}},
    }
end
function SliderBar:getSize() return Geom:new{w = self.dimen.w, h = self.dimen.h} end
function SliderBar:_ratio()
    return math.max(0, math.min(1, (self.value - self.min) / math.max(1, self.max - self.min)))
end
function SliderBar:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    self.slide_dimen.x, self.slide_dimen.y = x, y
    local track_h = math.max(1, Skin.line("medium"))
    local marker = Skin.dp(9, 8, 12)
    local bar_y = y + math.floor((self.dimen.h - track_h) / 2)
    local ratio = self:_ratio()
    local fill_w = math.floor(self.track_w * ratio)
    local marker_x = x + math.floor((self.track_w - marker) * ratio)
    local fill_color = self.enabled == false
        and (Blitbuffer.COLOR_LIGHT_GRAY or Blitbuffer.COLOR_GRAY)
        or Blitbuffer.COLOR_BLACK
    bb:paintRect(x, bar_y, self.track_w, track_h, Blitbuffer.COLOR_GRAY)
    if fill_w > 0 then bb:paintRect(x, bar_y, math.min(self.track_w, fill_w), track_h, fill_color) end
    bb:paintRect(marker_x, y + math.floor((self.dimen.h - marker) / 2), marker, marker, fill_color)
end
function SliderBar:_refresh(force)
    if not self.owner or self.owner.closed then return end
    local interval = Screen.low_pan_rate and .10 or .04
    -- 墙面时钟而不是 os.clock：后者是 CPU 时间，UI 卡住时不增长，
    -- 会把拖动刷新的节流窗口拖成几十秒（滑条看上去不跟手）
    local now = U.now()
    if not force and now - (tonumber(self.last_refresh) or 0) < interval then return end
    self.last_refresh = now
    local region=self.refresh_dimen or self.owner.panel_dimen
    if not region then return end
    Repaint.setDirty(self.owner, function() return "ui", Skin.expand_region(region, Skin.dp(2, 2, 3)) end)
end
function SliderBar:setValue(value, force)
    self.value = math.max(self.min, math.min(self.max, tonumber(value) or self.value))
    if self.value_widget and type(self.value_widget.setText) == "function" then
        self.value_widget:setText(tostring(math.floor(self.value + .5)) .. tostring(self.value_suffix or ""))
    end
    self:_refresh(force ~= false)
end
function SliderBar:_set_from_position(ges, force)
    if self.enabled == false then return true end
    if not (self.owner and self.owner._controls_ready==true) then return true end
    local pos = ges and ges.pos
    if not pos then return false end
    local ratio = math.max(0, math.min(1, (pos.x - self.dimen.x) / math.max(1, self.track_w)))
    local target = math.floor(self.min + ratio * (self.max - self.min) + .5)
    local actual = target
    if self.on_change then
        local ok, result = Safe.safe(self.on_change, target, force and "commit" or "drag")
        if not ok then
            logger.warn("[XRead][ReaderToolbar] slider action failed", tostring(result))
            return true
        end
        if result == false then return true end
        if tonumber(result) then actual = tonumber(result) end
    end
    self:setValue(actual, force)
    return true
end
function SliderBar:onTapSlide(_, ges) return self:_set_from_position(ges, true) end
function SliderBar:onPanSlide(_, ges)
    if not (self.owner and self.owner._controls_ready==true) then return true end
    local direction=tostring(ges and ges.direction or "")
    local horizontal=direction=="east" or direction=="west"
    local relative=ges and ges.relative
    if not horizontal and relative then
        local dx=math.abs(tonumber(relative.x) or 0)
        local dy=math.abs(tonumber(relative.y) or 0)
        horizontal=dx>=Skin.dp(8,6,12) and dx>dy*1.25
    end
    if not horizontal then return true end
    return self:_set_from_position(ges, false)
end
function SliderBar:handleEvent(event) return InputContainer.handleEvent(self, event) end
function M.buildLightControl(opts)
    opts = opts or {}
    local width = math.max(120, math.floor(tonumber(opts.width) or 300))
    local height = math.max(36, math.floor(tonumber(opts.height) or Skin.dp(56, 48, 64)))
    local min_v = tonumber(opts.min) or 0
    local max_v = tonumber(opts.max) or 100
    if max_v <= min_v then max_v = min_v + 1 end
    local value = math.max(min_v, math.min(max_v, tonumber(opts.value) or min_v))
    local gap = Skin.dp(9, 7, 12)
    local icon_w = math.min(Skin.dp(36, 31, 46), math.floor(height * .82))
    local btn = math.max(24, math.min(Skin.dp(50, 43, 56), height - 4))
    local track_w = math.max(40, width - icon_w - btn * 2 - gap * 4)
    local enabled = opts.enabled ~= false
    local active = opts.active == true
    local icon_size = math.floor(icon_w * .68)
    local function icon_opts(key)
        return {
            icon_key = key,
            face = Tokens.tf("toolbar.title"),
            fgcolor = enabled and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_GRAY,
        }
    end
    local function bulb_key(on) return on and "frontlight-on" or "frontlight-off" end
    local control
    local slider
    local function repaint_control()
        if control and control.owner and not control.closed then
            Repaint.setDirty(control.owner, Repaint.panel_mode())
        end
    end
    local on_change = function(target, phase)
        if type(opts.on_change) == "function" then
            local ok, res = Safe.safe(opts.on_change, target, phase)
            if ok and res ~= false and tonumber(res) then return tonumber(res) end
            if not ok then logger.warn("[XRead][ReaderToolbar] light change failed", tostring(res)) end
        end
        return target
    end
    local initial_key = bulb_key(active)
    local bulb_align = Ui.icon(initial_key, icon_w, height, icon_size, icon_opts(initial_key))
    local function apply_active(on)
        on = on == true
        local key = bulb_key(on)
        active = on
        Ui.set_icon(bulb_align, key, icon_size, icon_opts(key))
        if control then
            control.active = on
            control.icon_key = key
        end
    end
    local bulb = TapBox:new{
        dimen = Geom:new{w = icon_w, h = height},
        enabled = enabled and type(opts.on_toggle) == "function",
        callback = function()
            if not control or control.closed then return end
            local ok, res = Safe.safe(opts.on_toggle)
            if not ok or res == nil then return end
            local new_active, new_value
            if type(res) == "table" then
                if res.on ~= nil then new_active = res.on == true end
                if res.value ~= nil then new_value = tonumber(res.value) end
            else
                new_active = res == true
            end
            if new_active ~= nil then apply_active(new_active) end
            if new_value and slider then slider:setValue(new_value, false) end
            repaint_control()
        end,
    }
    bulb[1] = bulb_align
    slider = SliderBar:new{
        dimen = Geom:new{w = track_w, h = height},
        track_w = track_w,
        min = min_v, max = max_v, value = value,
        enabled = enabled,
        on_change = on_change,
    }
    local function step(delta)
        if not enabled then return end
        local target = math.max(min_v, math.min(max_v, (tonumber(slider.value) or value) + delta))
        local actual = on_change(target, "commit")
        slider:setValue(actual or target, true)
    end
    local minus = TapBox:new{
        dimen = Geom:new{w = btn, h = height},
        enabled = enabled,
        callback = function()
            if control and control.closed then return end
            step(-1)
        end,
    }
    minus[1] = circle_icon_button("minus", btn, height, enabled)
    local plus = TapBox:new{
        dimen = Geom:new{w = btn, h = height},
        enabled = enabled,
        callback = function()
            if control and control.closed then return end
            step(1)
        end,
    }
    plus[1] = circle_icon_button("plus", btn, height, enabled)
    local row = HorizontalGroup:new{
        align = "center",
        bulb,
        HorizontalSpan:new{ width = gap },
        minus,
        HorizontalSpan:new{ width = gap },
        slider,
        HorizontalSpan:new{ width = gap },
        plus,
    }
    control = InputContainer:new{
        dimen = Geom:new{w = width, h = height},
        [1] = row,
        slider = slider,
        bulb = bulb,
        minus = minus,
        plus = plus,
        active = active,
        icon_key = initial_key,
        _controls_ready = true,
        closed = false,
        setActive = function(self, on)
            local changed = (active ~= (on == true))
            if changed then apply_active(on == true) end
            return changed
        end,
        setValue = function(self, v, force)
            local actual = math.max(min_v, math.min(max_v, tonumber(v) or value))
            slider:setValue(actual, force ~= false)
            return actual
        end,
    }
    -- 滑条需要顶层浮层作为 owner（UIManager:setDirty 只认窗口栈里的 widget）；
    -- 面板建好后再 bind，未绑定时使用自身（无区域则跳过刷新，不报错）。
    control.bind = function(self, owner)
        self.owner = owner
        slider.owner = owner or self
        return self
    end
    slider.owner = control
    control.panel_dimen = control.dimen
    return control
end
function M._light_row(self, root, setting, x, y, width, height)
    if type(setting) ~= "table" then return end
    local enabled = setting.enabled ~= false
    local label_w = math.max(Skin.dp(132, 112, 170), math.floor(width * .25))
    local button_w = Skin.dp(50, 43, 64)
    local gap = Skin.dp(9, 7, 12)
    local slider_w = math.max(1, width - label_w - button_w * 2 - gap * 2)
    local icon_w = Skin.dp(36, 31, 46)
    local icon_size = Skin.dp(24, 20, 31)
    local light_icon = setting.icon or (setting.active == true and "frontlight-on" or "frontlight-off")
    local value_text_w = Skin.dp(46, 39, 58)
    local label_text_w = math.max(1, label_w - icon_w - value_text_w)
    local value_widget = TextWidget:new{
        text = tostring(math.floor((tonumber(setting.value) or 0) + .5)),
        face = Tokens.tf("toolbar.menu_item"),
        bold = true,
        fgcolor = enabled and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_GRAY,
    }
    local label_content = HorizontalGroup:new{
        align = "center",
        icon_box(light_icon, icon_w, height, enabled, icon_size),
        Ui.textbox(tostring(setting.label or ""), label_text_w, height,
            Tokens.tf("toolbar.menu_hint"), {alignment = "left", halign = "left", bold = true}),
        CenterContainer:new{dimen = Geom:new{w = value_text_w, h = height}, value_widget},
    }
    local label = TapBox:new{dimen = Geom:new{w = label_w, h = height}, enabled = false}
    label[1] = label_content
    local slider = SliderBar:new{
        dimen = Geom:new{w = slider_w, h = height},
        track_w = slider_w,
        min = tonumber(setting.min) or 0,
        max = tonumber(setting.max) or 100,
        value = tonumber(setting.value) or 0,
        owner = self,
        value_widget = value_widget,
        on_change = function(target, interaction)
            if type(setting.on_set) ~= "function" then return target end
            local result = setting.on_set(target, interaction)
            if result == false then return false end
            return tonumber(result) or target
        end,
    }
    slider.refresh_dimen=Geom:new{x=x,y=y,w=width,h=height}
    local slider_key=tostring(setting.icon or "frontlight")
    self._sliders[slider_key]=slider
    local function adjust(callback, direction)
        if type(callback) ~= "function" then return end
        local ok, result = Safe.safe(callback)
        if not ok then
            logger.warn("[XRead][ReaderToolbar] light step failed", tostring(direction), tostring(result))
            return
        end
        if result ~= false then slider:setValue(tonumber(result) or slider.value, true) end
    end
    local minus = TapBox:new{
        dimen = Geom:new{w = button_w, h = height}, enabled = enabled and type(setting.on_decrease) == "function",
        callback = function() adjust(setting.on_decrease, "-") end,
    }
    minus[1] = circle_icon_button("minus", button_w, height, enabled)
    local plus = TapBox:new{
        dimen = Geom:new{w = button_w, h = height}, enabled = enabled and type(setting.on_increase) == "function",
        callback = function() adjust(setting.on_increase, "+") end,
    }
    plus[1] = circle_icon_button("plus", button_w, height, enabled)
    root[#root + 1] = OffsetContainer:new{
        x_off = x, y_off = y,
        HorizontalGroup:new{
            align = "center",
            label,
            minus,
            HorizontalSpan:new{width = gap},
            slider,
            HorizontalSpan:new{width = gap},
            plus,
        },
    }
end
M.SliderBar = SliderBar
M.circle_icon_button = circle_icon_button
return M
