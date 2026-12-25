-- xread/panels/setting_rows.lua — 设置类面板行级控件（分段按钮 / 步进器）。
local Timer = require("xread.core.timer"); local InputContainer = require("ui/widget/container/inputcontainer")
local FrameContainer = require("ui/widget/container/framecontainer")
local CenterContainer = require("ui/widget/container/centercontainer")
local TextWidget = require("ui/widget/textwidget")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local GestureRange = require("ui/gesturerange")
local Geom = require("ui/geometry")
local Font = require("ui/font")
local Screen = require("device").screen
local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local Autotest = require("xread.core.autotest")
local M = {}
--- 分段按钮类。face 可传 "cfont"/size 字符串或 face 对象；
--- 同一面板内多次使用时建议只创建一次，按钮之间才能共用同一字体对象。
function M.segButton(face)
    local seg_face = face or Font:getFace("cfont", 17)
    local SegButton = InputContainer:extend{
        text = nil, width = nil, height = nil, active = false, callback = nil,
        level_key = nil,
    }
    function SegButton:_redraw()
        local on = self.active or self._pressed
        local bg = on and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE; local fg = on and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK
        local tw = TextWidget:new{
            text = tostring(self.text or ""), face = seg_face, bold = on,
            fgcolor = fg, max_width = math.max(1, self.width - Screen:scaleBySize(8)),
        }
        self.text_widget = tw
        self[1] = FrameContainer:new{
            bordersize = 1, color = Blitbuffer.COLOR_BLACK, radius = 6,
            background = bg, width = self.width, height = self.height,
            padding = 0, margin = 0,
            CenterContainer:new{
                dimen = Geom:new{ w = math.max(1, self.width - 2),
                    h = math.max(1, self.height - 2) },
                tw,
            },
        }
    end
    function SegButton:init()
        self._alive = true; self:_redraw()
        self.dimen = Geom:new{ w = self.width, h = self.height }
        self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = self.dimen } } }
    end
    function SegButton:setActive(v)
        if self.active == v then return end
        self.active = v
        self:_redraw()
    end
    function SegButton:setText(t)
        if tostring(self.text or "") == tostring(t or "") then return end
        self.text = t
        self:_redraw()
    end
    function SegButton:_dirty() if self.on_dirty then self.on_dirty(self) end end
    function SegButton:_finish_press()
        if not self._pressed then return end
        self._pressed = false; self:_redraw(); self:_dirty()
        if self.callback then self.callback() end
    end
    function SegButton:onTap()
        if self._pressed then return true end
        self._pressed = true; self:_redraw(); self:_dirty()
        Timer.after(Timer.key_for(self, "press"), 0.12, function()
            if self._alive ~= false then self:_finish_press() end
        end, Timer.app_scope())
        return true
    end
    function SegButton:free() self._alive = false; Timer.cancel(Timer.key_for(self, "press")); InputContainer.free(self) end
    -- 自动验收：报出每个按钮的中心坐标，用例按「文字 → 坐标」点击
    function SegButton:paintTo(bb, x, y)
        self._screen_rect = Geom:new{ x = math.floor(x), y = math.floor(y), w = self.width, h = self.height }
        if not self._pos_logged and Autotest.enabled() then
            self._pos_logged = true
            Autotest.logf("test_seg text=%s x=%d y=%d w=%d h=%d active=%s",
                tostring(self.text or ""),
                math.floor(x + self.width / 2), math.floor(y + self.height / 2),
                self.width, self.height, tostring(self.active))
        end
        return InputContainer.paintTo(self, bb, x, y)
    end
    return SegButton
end
--- 一组分段按钮：options = { { key=, label= }, ... }
-- opts: class（必填）、options、cur_key、width、height、gap、on_choose(key)
function M.group(opts)
    local class = opts.class
    local cur = opts.cur_key
    local gap = opts.gap or Screen:scaleBySize(8)
    local box = HorizontalGroup:new{ align = "center" }
    for i, opt in ipairs(opts.options) do
        local key = opt.key
        box[#box + 1] = class:new{
            text = opt.label, width = opts.width, height = opts.height,
            active = (cur == key), level_key = key,
            callback = function()
                if opts.on_choose then opts.on_choose(key) end
            end,
        }
        if i < #opts.options then
            box[#box + 1] = HorizontalSpan:new{ width = gap }
        end
    end
    return box
end
--- 步进器「－ 值 ＋」。返回 box, value_widget。
-- opts: btn_w、value_w、height、value(当前值)、suffix、on_change(delta)
function M.stepper(opts)
    local face_row = opts.face or Font:getFace("cfont", 19)
    local btn_h = opts.height or Screen:scaleBySize(32)
    local function stepButton(text, delta)
        return Button:new{
            text = text, text_font_face = "cfont", text_font_size = 22,
            text_font_bold = true, bordersize = 1, radius = 6,
            width = opts.btn_w, height = btn_h,
            callback = function()
                if opts.on_change then opts.on_change(delta) end
            end,
        }
    end
    local value_w = TextWidget:new{
        text = tostring(opts.value or 0) .. (opts.suffix or ""),
        face = face_row, bold = true, fgcolor = Blitbuffer.COLOR_BLACK,
    }
    local box = HorizontalGroup:new{ align = "center",
        stepButton("－", -1),
        CenterContainer:new{ dimen = Geom:new{ w = opts.value_w, h = opts.height }, value_w },
        stepButton("＋", 1),
    }
    return box, value_w
end
return M
