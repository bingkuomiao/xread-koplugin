local Screen = require("device").screen
local Device = require("device")
local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local CenterContainer = require("ui/widget/container/centercontainer")
local FrameContainer = require("ui/widget/container/framecontainer")
local InputContainer = require("ui/widget/container/inputcontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local RightContainer = require("ui/widget/container/rightcontainer")
local OverlapGroup = require("ui/widget/overlapgroup")
local Widget = require("ui/widget/widget")
local TextWidget = require("ui/widget/textwidget")
local Autotest = require("xread.core.autotest")
local Err = require("xread.core.err")
local Repaint = require("xread.xreadui.repaint")
local _ = require("gettext")
local Safe = Err.scope("pinlockscreen")
local M = {}
local WallpaperBg = Widget:extend{ bb = nil, dimen = nil }
function WallpaperBg:init()
    if not self.dimen then
        self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    end
end
function WallpaperBg:getSize() return self.dimen end
function WallpaperBg:paintTo(bb, x, y)
    local w, h = self.dimen.w, self.dimen.h
    local src = self.bb
    if not src then
        bb:paintRect(x, y, w, h, Blitbuffer.COLOR_WHITE)
        return
    end
    local sw = math.min(w, src:getWidth())
    local sh = math.min(h, src:getHeight())
    if sw > 0 and sh > 0 then bb:blitFrom(src, x, y, 0, 0, sw, sh) end
    if sw < w then bb:paintRect(x + sw, y, w - sw, h, Blitbuffer.COLOR_WHITE) end
    if sh < h then bb:paintRect(x, y + sh, w, h - sh, Blitbuffer.COLOR_WHITE) end
end
local IconWidget = Widget:extend{ kind = "backspace", w = 0, h = 0, color = Blitbuffer.COLOR_BLACK }
function IconWidget:getSize() return Geom:new{ w = self.w, h = self.h } end
function IconWidget:paintTo(bb, x, y)
    local w, h = self.w, self.h
    if w <= 0 or h <= 0 then return end
    local thick = math.max(2, math.floor(math.min(w, h) * 0.10))
    local c = self.color or Blitbuffer.COLOR_BLACK
    local function seg(ax, ay, bx, by)
        local dx, dy = bx - ax, by - ay
        local steps = math.max(1, math.max(math.abs(dx), math.abs(dy)))
        for i = 0, steps do
            local px, py = ax + dx * i / steps, ay + dy * i / steps
            bb:paintRect(math.floor(px - thick / 2 + 0.5), math.floor(py - thick / 2 + 0.5), thick, thick, c)
        end
    end
    if self.kind == "backspace" then
        local tipx, tipy = x, y + h / 2
        local lx = x + w * 0.32
        seg(tipx, tipy, lx, y + h * 0.14)
        seg(lx, y + h * 0.14, x + w, y + h * 0.14)
        seg(x + w, y + h * 0.14, x + w, y + h * 0.86)
        seg(x + w, y + h * 0.86, lx, y + h * 0.86)
        seg(lx, y + h * 0.86, tipx, tipy)
        local cx, rw, rh = x + w * 0.68, w * 0.13, h * 0.14
        seg(cx - rw, tipy - rh, cx + rw, tipy + rh)
        seg(cx - rw, tipy + rh, cx + rw, tipy - rh)
    else
        local ex, ey = x + w * 0.78, y + h * 0.16
        local by, lx = y + h * 0.68, x + w * 0.22
        seg(ex, ey, ex, by)
        seg(ex, by, lx, by)
        seg(lx, by, x + w * 0.46, y + h * 0.42)
        seg(lx, by, x + w * 0.46, y + h * 0.94)
    end
end
local InputLine = InputContainer:extend{
    width = nil, height = nil, text_widget = nil, pad_left = 0, line_size = 2,
}
function InputLine:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }; self[1] = self.text_widget; self.ges_events = {}
end
function InputLine:getSize() return self.dimen end
function InputLine:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    self.dimen.w, self.dimen.h = self.width, self.height
    local ts = self.text_widget:getSize()
    local top = self.height - self.line_size
    self.text_widget:paintTo(bb, x + self.pad_left, y + math.max(0, math.floor((top - ts.h) / 2)))
    bb:paintRect(x, y + top, self.width, self.line_size, Blitbuffer.COLOR_BLACK)
end
local KeyButton = InputContainer:extend{
    text = nil, icon_kind = nil, width = nil, height = nil,
    font_size = 26, bold = false, callback = nil, log_name = nil, owner = nil,
    press_delay = 0.12, text_color = Blitbuffer.COLOR_BLACK,
}
function KeyButton:init()
    self.dimen = Geom:new{ w = self.width, h = self.height }
    self._alive = true
    if self.icon_kind then
        self.content = IconWidget:new{ kind = self.icon_kind, w = self.icon_w, h = self.icon_h, color = self.text_color }
    else
        self.content = TextWidget:new{ text = tostring(self.text or ""), face = Font:getFace("cfont", self.font_size or 26),
            bold = self.bold == true, fgcolor = self.text_color, max_width = math.max(1, self.width - 8) }
    end
    self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = self.dimen } } }
end
function KeyButton:_set_pressed(pressed)
    if self._pressed == pressed then return end
    self._pressed = pressed
    local color = pressed and Blitbuffer.COLOR_WHITE or self.text_color
    if self.icon_kind then self.content.color = color else self.content.fgcolor = color end
end
function KeyButton:_dirty_region()
    if self.owner and self.owner.refresh_region and self._abs_x and self._abs_y then
        self.owner:refresh_region(self._abs_x, self._abs_y, self.width, self.height)
    end
end
function KeyButton:_finish_press()
    if not self._alive then return end
    self._press_fn = nil
    self:_set_pressed(false)
    self:_dirty_region()
    if self.callback then self.callback() end
end
function KeyButton:onTap()
    if self._pressed or not self._alive then return true end
    self:_set_pressed(true)
    self:_dirty_region()
    local delay = tonumber(self.press_delay) or 0.12
    if delay <= 0 then
        self:_finish_press()
        return true
    end
    local fn = function() self:_finish_press() end
    self._press_fn = fn
    local owner = self.owner
    if owner and owner.schedule_release then
        owner:schedule_release(self, delay, fn)
    else
        self:_finish_press()
    end
    return true
end
function KeyButton:free()
    self._alive = false
    if self._press_fn then
        local owner = self.owner
        if owner and owner.cancel_release then owner:cancel_release(self) end
        self._press_fn = nil
    end
    if self.content and type(self.content.free) == "function" then self.content:free() end
    self.content = nil
    InputContainer.free(self)
end
function KeyButton:paintTo(bb, x, y)
    self._abs_x, self._abs_y = x, y
    self.dimen.x, self.dimen.y = x, y
    if self.log_name and not self._pos_logged then
        Safe.safe(function()
            if Autotest and Autotest.enabled and Autotest.enabled() then
                self._pos_logged = true
                Autotest.logf("pin_key text=%s x=%d y=%d w=%d h=%d",
                    tostring(self.log_name), math.floor(x + self.width / 2),
                    math.floor(y + self.height / 2), self.width, self.height)
            end
        end)
    end
    if self._pressed then
        local inset = math.max(2, math.floor(self.width * 0.035))
        local radius = math.max(2, math.floor(self.height * 0.06))
        bb:paintRoundedRect(x + inset, y + inset, self.width - inset * 2,
            self.height - inset * 2, Blitbuffer.COLOR_BLACK, radius)
    end
    local cs = self.content:getSize()
    self.content:paintTo(bb, x + math.floor((self.width - cs.w) / 2),
        y + math.floor((self.height - cs.h) / 2))
end
local PinLockScreen = InputContainer:extend{
    name = "xread_pinlock", modal = true, covers_fullscreen = true,
    stop_events_propagation = true, _xread_pinlock = true, _xread_owned = true,
    title = nil, prompt = nil, input_text = nil, input_placeholder = false,
    status_text = nil, cancelable = false, bg_bb = nil,
    on_key = nil, on_clear = nil, on_delete = nil, on_confirm = nil, on_cancel = nil,
}
function PinLockScreen:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.sw, self.sh = sw, sh
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self.full_dimen = self.dimen
    self._xread_refresh_mode = Repaint.panel_mode()
    self._xread_refresh_region = nil
    local card_w = math.floor(sw * 0.60)
    local pad_x = math.floor(sw * 0.038)
    local top_pad = math.floor(sh * 0.028)
    local bottom_pad = math.floor(sh * 0.030)
    local title_h = math.max(30, math.floor(sh * 0.034))
    local input_h = math.max(48, math.floor(sh * 0.052))
    local status_h = math.max(22, math.floor(sh * 0.028))
    local key_h = math.max(64, math.floor(sh * 0.086))
    local gap1 = math.floor(sh * 0.018)
    local gap2 = math.floor(sh * 0.008)
    local gap3 = math.floor(sh * 0.020)
    local inner_w = card_w - pad_x * 2
    inner_w = inner_w - (inner_w % 3)
    card_w = inner_w + pad_x * 2
    local key_w = math.floor(inner_w / 3)
    local keypad_h = key_h * 4
    local content_h = top_pad + title_h + gap1 + input_h + gap2 + status_h + gap3 + keypad_h + bottom_pad
    self.card_w, self.card_h = card_w, content_h + 2
    local cancel_w = self.cancelable and math.floor(inner_w * 0.18) or 0
    self.title = tostring(self.title or _("输入密码"))
    self.prompt = tostring(self.prompt or _("输入密码"))
    self.title_tw = TextWidget:new{ text = self.title, face = Font:getFace("cfont", 28), bold = true,
        fgcolor = Blitbuffer.COLOR_BLACK, max_width = math.max(1, inner_w - (cancel_w > 0 and (cancel_w + 12) or 0)) }
    local title_left = LeftContainer:new{ dimen = Geom:new{ w = inner_w, h = title_h }, self.title_tw }
    self.title_left = title_left
    if self.cancelable and cancel_w > 0 then
        local cancel_btn = KeyButton:new{
            text = _("取消"), width = cancel_w, height = title_h, font_size = 18,
            owner = self, log_name = "取消", press_delay = 0.08,
            callback = function() if self.on_cancel then self.on_cancel() end end,
        }
        self.cancel_btn = cancel_btn
        self.title_holder = OverlapGroup:new{ dimen = Geom:new{ w = inner_w, h = title_h }, title_left,
            RightContainer:new{ dimen = Geom:new{ w = inner_w, h = title_h }, cancel_btn } }
    else
        self.title_holder = title_left
    end
    local placeholder = self.input_placeholder == true or self.input_text == nil or self.input_text == ""
    self.input_placeholder = placeholder
    local display = placeholder and self.prompt or tostring(self.input_text)
    self._display_input = display
    self.input_tw = TextWidget:new{ text = display, face = Font:getFace("cfont", 23), bold = false,
        fgcolor = placeholder and Blitbuffer.COLOR_DARK_GRAY or Blitbuffer.COLOR_BLACK, max_width = math.max(1, inner_w - 12) }
    self.input_line = InputLine:new{ width = inner_w, height = input_h, text_widget = self.input_tw,
        pad_left = math.max(4, math.floor(sw * 0.006)), line_size = 2 }
    local status = self.status_text
    if status == nil or status == "" then status = " " end
    self.status_text = tostring(status)
    self.status_tw = TextWidget:new{ text = self.status_text, face = Font:getFace("cfont", 16), bold = false,
        fgcolor = Blitbuffer.COLOR_DARK_GRAY, max_width = inner_w }
    self.status_holder = LeftContainer:new{ dimen = Geom:new{ w = inner_w, h = status_h }, self.status_tw }
    local card_x = math.floor((sw - card_w) / 2)
    local card_y = math.floor((sh - self.card_h) / 2)
    local cx, cy = card_x + 1 + pad_x, card_y + 1
    self.title_left.dimen.x, self.title_left.dimen.y = cx, cy + top_pad
    self.input_line.dimen.x, self.input_line.dimen.y = cx, cy + top_pad + title_h + gap1
    self.status_holder.dimen.x, self.status_holder.dimen.y = cx,
        cy + top_pad + title_h + gap1 + input_h + gap2
    local function make_row(items)
        local row = HorizontalGroup:new{ align = "center" }
        for i = 1, #items do row[#row + 1] = items[i] end
        return row
    end
    local keypad = VerticalGroup:new{ align = "center" }
    local digits = { "1", "2", "3", "4", "5", "6", "7", "8", "9" }
    for row_idx = 0, 2 do
        local items = {}
        for col_idx = 1, 3 do
            local d = digits[row_idx * 3 + col_idx]
            items[#items + 1] = KeyButton:new{
                text = d, width = key_w, height = key_h, font_size = 27,
                owner = self, log_name = d,
                callback = function() if self.on_key then self.on_key(d) end end,
            }
        end
        keypad[#keypad + 1] = make_row(items)
    end
    local icon_w = math.max(24, math.floor(key_w * 0.25))
    local icon_h = math.max(22, math.floor(key_h * 0.36))
    self.backspace_btn = KeyButton:new{
        icon_kind = "backspace", icon_w = icon_w, icon_h = icon_h,
        width = key_w, height = key_h, owner = self, log_name = "删除",
        callback = function() if self.on_delete then self.on_delete() end end,
    }
    local zero_btn = KeyButton:new{
        text = "0", width = key_w, height = key_h, font_size = 27,
        owner = self, log_name = "0",
        callback = function() if self.on_key then self.on_key("0") end end,
    }
    self.enter_btn = KeyButton:new{
        icon_kind = "enter", icon_w = icon_w, icon_h = icon_h,
        width = key_w, height = key_h, owner = self, log_name = "确定",
        callback = function() if self.on_confirm then self.on_confirm() end end,
    }
    keypad[#keypad + 1] = make_row({ self.backspace_btn, zero_btn, self.enter_btn })
    -- 旧版“清空/确定”文字按钮移除；self.on_clear 接口保留兼容，不再占独立按键。
    local content = VerticalGroup:new{ align = "left" }
    local function gap(px) content[#content + 1] = VerticalSpan:new{ width = px } end
    gap(top_pad)
    content[#content + 1] = self.title_holder
    gap(gap1)
    content[#content + 1] = self.input_line
    gap(gap2)
    content[#content + 1] = self.status_holder
    gap(gap3)
    content[#content + 1] = keypad
    gap(bottom_pad)
    local card = FrameContainer:new{ bordersize = 1, color = Blitbuffer.COLOR_BLACK, radius = 10,
        background = Blitbuffer.COLOR_WHITE, margin = 0, padding_left = pad_x, padding_right = pad_x,
        padding_top = 0, padding_bottom = 0, width = card_w, content }
    self.wallpaper_bg = WallpaperBg:new{ bb = self.bg_bb }
    self.card = card
    self[1] = OverlapGroup:new{ dimen = self.dimen, allow_mirroring = false,
        self.wallpaper_bg, CenterContainer:new{ dimen = self.dimen, card } }
    self.ges_events = {}
    self.key_events = {}
end
function PinLockScreen:card_refresh_region()
    local margin = 2
    local x = math.floor((self.sw - self.card_w) / 2)
    local y = math.floor((self.sh - self.card_h) / 2)
    local x1 = math.max(0, x - margin)
    local y1 = math.max(0, y - margin)
    local x2 = math.min(self.sw, x + self.card_w + margin)
    local y2 = math.min(self.sh, y + self.card_h + margin)
    return Geom:new{ x = x1, y = y1, w = x2 - x1, h = y2 - y1 }
end
function PinLockScreen:onShow()
    self._shown = true
end
function PinLockScreen:onCloseWidget()
    self._shown = false
end
function PinLockScreen:refresh_region(x, y, w, h)
    if not self._shown then return end
    local x1 = math.max(0, math.floor(tonumber(x) or 0))
    local y1 = math.max(0, math.floor(tonumber(y) or 0))
    local x2 = math.min(self.sw, math.ceil((tonumber(x) or 0) + (tonumber(w) or 0)))
    local y2 = math.min(self.sh, math.ceil((tonumber(y) or 0) + (tonumber(h) or 0)))
    if x2 <= x1 or y2 <= y1 then return end
    Repaint.setDirty(self, Repaint.panel_mode(), Geom:new{ x = x1, y = y1, w = x2 - x1, h = y2 - y1 })
end
function PinLockScreen:_changed_region(changed_title, changed_input, changed_status)
    local x1, y1, x2, y2
    local function include(widget)
        local d = widget and widget.dimen
        if not d then return end
        local ax, ay = d.x or 0, d.y or 0
        local aw, ah = d.w or 0, d.h or 0
        if aw <= 0 or ah <= 0 then return end
        x1 = math.min(x1 or ax, ax)
        y1 = math.min(y1 or ay, ay)
        x2 = math.max(x2 or (ax + aw), ax + aw)
        y2 = math.max(y2 or (ay + ah), ay + ah)
    end
    if changed_title then include(self.title_left) end
    if changed_input then include(self.input_line) end
    if changed_status then include(self.status_holder) end
    if not x1 then
        local x = math.floor((self.sw - self.card_w) / 2)
        local y = math.floor((self.sh - self.card_h) / 2)
        return Geom:new{ x = math.max(0, x - 2), y = math.max(0, y - 2),
            w = math.min(self.sw, self.card_w + 4), h = math.min(self.sh, self.card_h + 4) }
    end
    x1, y1 = math.max(0, x1 - 2), math.max(0, y1 - 2)
    x2, y2 = math.min(self.sw, x2 + 2), math.min(self.sh, y2 + 2)
    return Geom:new{ x = x1, y = y1, w = x2 - x1, h = y2 - y1 }
end
function PinLockScreen:_input_text_region(from_w, to_w, size)
    local line, d = self.input_line, self.input_line.dimen
    local top, th = line.height - (line.line_size or 2), (size and size.h or 0)
    local tx, ty = d.x + (line.pad_left or 0), d.y + math.max(0, math.floor((top - th) / 2))
    local x1, x2 = math.max(0, math.floor(tx + from_w)), math.min(self.sw, math.ceil(tx + to_w) + 1)
    local y1, y2 = math.max(0, ty - 1), math.min(d.y + top - 1, ty + th + 1)
    if x2 <= x1 or y2 <= y1 then return nil end
    return Geom:new{ x = x1, y = y1, w = x2 - x1, h = y2 - y1 }
end
function PinLockScreen:update_view(opts)
    opts = opts or {}
    self.last_view = opts
    local changed_title, changed_input, changed_status = false, false, false
    local old_text, old_ph, input_region = self._display_input, self.input_placeholder, nil
    local old_size = self.input_tw:getSize()
    if opts.title ~= nil and tostring(opts.title) ~= tostring(self.title) then
        self.title = tostring(opts.title)
        self.title_tw:setText(self.title)
        changed_title = true
    end
    if opts.prompt ~= nil then self.prompt = tostring(opts.prompt) end
    if opts.input ~= nil then
        local text = tostring(opts.input or "")
        local placeholder = opts.placeholder == true
        if text ~= self._display_input or placeholder ~= self.input_placeholder then
            changed_input = true
        end
        self.input_text = text
        self._display_input = text
        self.input_placeholder = placeholder
        local color = placeholder and Blitbuffer.COLOR_DARK_GRAY or Blitbuffer.COLOR_BLACK
        local color_changed = self.input_tw.fgcolor ~= color
        self.input_tw.fgcolor = color
        self.input_tw:setText(text)
        local new_size = self.input_tw:getSize()
        if changed_input then
            if not old_ph and not placeholder and old_text ~= "" then
                local aw, bw = old_size.w, new_size.w
                if text == old_text .. " ●" then input_region = self:_input_text_region(aw, bw, new_size)
                elseif old_text == text .. " ●" then input_region = self:_input_text_region(bw, aw, new_size) end
            end
            input_region = input_region or self:_input_text_region(0, math.max(old_size.w, new_size.w), new_size)
        end
        if not changed_input and color_changed then self.input_tw:free() end
    end
    if opts.status ~= nil then
        local status = tostring(opts.status)
        if status == "" then status = " " end
        if status ~= tostring(self.status_text) then
            self.status_text = status
            self.status_tw:setText(status)
            changed_status = true
        end
    end
    if self._shown and (changed_title or changed_input or changed_status) then
        Safe.safe(function()
            local region = input_region
            if changed_title or changed_status or not region then
                region = self:_changed_region(changed_title, changed_input, changed_status)
            end
            Repaint.setDirty(self, Repaint.panel_mode(), region)
        end)
    end
end
function PinLockScreen:onKeyPress(key)
    if self.cancelable and self.on_cancel and Device and Device.input and Device.input.group
        and type(key) == "table" and type(key.match) == "function" then
        local ok_back, is_back = Safe.probe(function() return key:match(Device.input.group.Back) end)
        if ok_back and is_back then
            self.on_cancel()
            return true
        end
    end
    return true
end
function PinLockScreen:onKeyRepeat() return true end
function PinLockScreen:onGesture() return true end
function PinLockScreen:onClose() return true end
M.KeyButton = KeyButton
return PinLockScreen
