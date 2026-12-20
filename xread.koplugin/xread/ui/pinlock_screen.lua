-- xread.koplugin/xread/ui/pinlock_screen.lua
-- 0.7.98：PIN 密码锁屏/密码设置全屏数字键盘页。
-- 只负责渲染与把触摸/按键事件交给回调；密码校验、输错冷却、设置流程都在 core/pinlock.lua。
local Screen = require("device").screen
local Device = require("device")
local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local CenterContainer = require("ui/widget/container/centercontainer")
local FrameContainer = require("ui/widget/container/framecontainer")
local InputContainer = require("ui/widget/container/inputcontainer")
local TextWidget = require("ui/widget/textwidget")
local Autotest = require("xread.core.autotest")
local Err = require("xread.core.err")
local Repaint = require("xread.xreadui.repaint")
local _ = require("gettext")
local Safe = Err.scope("pinlockscreen")
local M = {}

local KeyButton = InputContainer:extend{
    text = nil, width = nil, height = nil, font_size = 22, bold = true,
    callback = nil, log_name = nil,
}
function KeyButton:init()
    local face = Font:getFace("cfont", self.font_size or 22)
    self[1] = FrameContainer:new{
        bordersize = 1, color = Blitbuffer.COLOR_BLACK, radius = 10,
        background = Blitbuffer.COLOR_WHITE, padding = 0, margin = 0,
        width = self.width, height = self.height,
        CenterContainer:new{
            dimen = Geom:new{ w = math.max(1, self.width - 2), h = math.max(1, self.height - 2) },
            TextWidget:new{
                text = tostring(self.text or ""), face = face, bold = self.bold == true,
                fgcolor = Blitbuffer.COLOR_BLACK,
                max_width = math.max(1, self.width - Screen:scaleBySize(12)),
            },
        },
    }
    self.dimen = Geom:new{ w = self.width, h = self.height }
    self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = self.dimen } } }
end
function KeyButton:onTap()
    if self.callback then self.callback() end
    return true
end
function KeyButton:paintTo(bb, x, y)
    if self.log_name and not self._pos_logged then
        Safe.safe(function()
            if Autotest and Autotest.enabled and Autotest.enabled() then
                self._pos_logged = true
                Autotest.logf("pin_key text=%s x=%d y=%d w=%d h=%d",
                    tostring(self.log_name),
                    math.floor(x + self.width / 2), math.floor(y + self.height / 2),
                    self.width, self.height)
            end
        end)
    end
    return InputContainer.paintTo(self, bb, x, y)
end

local PinLockScreen = InputContainer:extend{
    name = "xread_pinlock",
    modal = true,
    covers_fullscreen = true,
    stop_events_propagation = true,
    _xread_pinlock = true,
    _xread_owned = true,
    title = nil,
    prompt = nil,
    input_text = nil,
    status_text = nil,
    cancelable = false,
    on_key = nil,
    on_clear = nil,
    on_delete = nil,
    on_confirm = nil,
    on_cancel = nil,
}
function PinLockScreen:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.sw, self.sh = sw, sh
    self.dimen = Geom:new{ w = sw, h = sh, x = 0, y = 0 }
    self.full_dimen = self.dimen
    self._xread_refresh_mode = Repaint.panel_mode()
    self._xread_refresh_region = nil
    local content_w = math.floor(sw * 0.86)

    self.title_tw = TextWidget:new{
        text = tostring(self.title or _("密码锁屏")),
        face = Font:getFace("cfont", 25), bold = true,
        fgcolor = Blitbuffer.COLOR_BLACK, max_width = content_w,
    }
    self.prompt_tw = TextWidget:new{
        text = tostring(self.prompt or _("请输入 4–8 位数字密码")),
        face = Font:getFace("cfont", 17), bold = false,
        fgcolor = Blitbuffer.COLOR_BLACK, max_width = content_w,
    }
    local indicator_w = math.floor(sw * 0.58)
    local indicator_h = math.max(Screen:scaleBySize(54), math.floor(sh * 0.072))
    self.indicator_tw = TextWidget:new{
        text = tostring(self.input_text or _("输入密码")),
        face = Font:getFace("cfont", 23), bold = true,
        fgcolor = Blitbuffer.COLOR_BLACK, max_width = indicator_w - Screen:scaleBySize(16),
    }
    local indicator = FrameContainer:new{
        bordersize = 1, color = Blitbuffer.COLOR_BLACK, radius = 8,
        background = Blitbuffer.COLOR_WHITE, padding = 0, margin = 0,
        width = indicator_w, height = indicator_h,
        CenterContainer:new{
            dimen = Geom:new{ w = math.max(1, indicator_w - 2), h = math.max(1, indicator_h - 2) },
            self.indicator_tw,
        },
    }
    local status_h = math.max(Screen:scaleBySize(24), math.floor(sh * 0.031))
    self.status_tw = TextWidget:new{
        text = tostring(self.status_text or " "),
        face = Font:getFace("cfont", 15), bold = true,
        fgcolor = Blitbuffer.COLOR_BLACK, max_width = content_w,
    }
    local status_box = CenterContainer:new{
        dimen = Geom:new{ w = sw, h = status_h }, self.status_tw,
    }

    local key_w = math.floor(sw * 0.21)
    local key_h = math.floor(sh * 0.076)
    local gap = math.floor(sw * 0.024)
    local function key_row(items, action_row)
        local row = HorizontalGroup:new{ align = "center" }
        for i, item in ipairs(items) do
            row[#row + 1] = item
            if i < #items then row[#row + 1] = HorizontalSpan:new{ width = gap } end
        end
        return row
    end
    local function digit_btn(label, cb, font_size)
        return KeyButton:new{
            text = label, width = key_w, height = key_h,
            font_size = font_size or 23, callback = cb, log_name = label,
        }
    end
    local keypad = VerticalGroup:new{ align = "center" }
    local digits = { "1", "2", "3", "4", "5", "6", "7", "8", "9" }
    for row_idx = 0, 2 do
        local row_items = {}
        for col_idx = 1, 3 do
            local d = digits[row_idx * 3 + col_idx]
            row_items[#row_items + 1] = digit_btn(d, function()
                if self.on_key then self.on_key(d) end
            end)
        end
        keypad[#keypad + 1] = key_row(row_items)
        keypad[#keypad + 1] = VerticalSpan:new{ width = gap }
    end
    keypad[#keypad + 1] = key_row({
        digit_btn(_("清空"), function()
            if self.on_clear then self.on_clear() end
        end, 17),
        digit_btn("0", function()
            if self.on_key then self.on_key("0") end
        end),
        digit_btn(_("删除"), function()
            if self.on_delete then self.on_delete() end
        end, 17),
    })
    local confirm_w = key_w * 2 + gap
    local confirm_btn = KeyButton:new{
        text = _("确定"), width = confirm_w, height = key_h,
        font_size = 21, callback = function()
            if self.on_confirm then self.on_confirm() end
        end, log_name = "确定",
    }
    local action_items
    if self.cancelable then
        local cancel_btn = KeyButton:new{
            text = _("取消"), width = key_w, height = key_h,
            font_size = 19, bold = false, callback = function()
                if self.on_cancel then self.on_cancel() end
            end, log_name = "取消",
        }
        action_items = { cancel_btn, confirm_btn }
    else
        confirm_btn = KeyButton:new{
            text = _("确定"), width = key_w * 3 + gap * 2, height = key_h,
            font_size = 21, callback = function()
                if self.on_confirm then self.on_confirm() end
            end, log_name = "确定",
        }
        action_items = { confirm_btn }
    end

    local content = VerticalGroup:new{ align = "center" }
    content[#content + 1] = VerticalSpan:new{ width = math.floor(sh * 0.035) }
    content[#content + 1] = self.title_tw
    content[#content + 1] = VerticalSpan:new{ width = math.floor(sh * 0.014) }
    content[#content + 1] = self.prompt_tw
    content[#content + 1] = VerticalSpan:new{ width = math.floor(sh * 0.016) }
    content[#content + 1] = indicator
    content[#content + 1] = VerticalSpan:new{ width = math.floor(sh * 0.010) }
    content[#content + 1] = status_box
    content[#content + 1] = VerticalSpan:new{ width = math.floor(sh * 0.018) }
    content[#content + 1] = keypad
    content[#content + 1] = VerticalSpan:new{ width = gap }
    content[#content + 1] = key_row(action_items)

    self[1] = FrameContainer:new{
        bordersize = 0, padding = 0, margin = 0,
        background = Blitbuffer.COLOR_WHITE, width = sw, height = sh,
        CenterContainer:new{ dimen = Geom:new{ w = sw, h = sh }, content },
    }
    self.ges_events = {}
    self.key_events = {}
end
function PinLockScreen:onShow()
    self._shown = true
end
function PinLockScreen:onCloseWidget()
    self._shown = false
end
function PinLockScreen:update_view(opts)
    opts = opts or {}
    self.last_view = opts
    if opts.title ~= nil then
        self.title = opts.title
        self.title_tw:setText(tostring(opts.title or ""))
    end
    if opts.prompt ~= nil then
        self.prompt = opts.prompt
        self.prompt_tw:setText(tostring(opts.prompt or ""))
    end
    if opts.input ~= nil then
        self.input_text = opts.input
        self.indicator_tw:setText(tostring(opts.input or ""))
    end
    if opts.status ~= nil then
        self.status_text = opts.status
        self.status_tw:setText(tostring(opts.status or " "))
    end
    if self._shown then
        Safe.safe(function() Repaint.setDirty(self, Repaint.panel_mode()) end)
    end
end
-- 全屏锁屏/设置页拦截所有输入：触摸只在键盘按钮命中时被回调消费，其余点击吞掉；
-- 按键一律吞掉（解锁页连返回键也不放行，设置页返回键等价取消）。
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
function PinLockScreen:onKeyRepeat()
    return true
end
function PinLockScreen:onGesture()
    return true
end
function PinLockScreen:onClose()
    return true
end
M.KeyButton = KeyButton
return PinLockScreen