-- xread.koplugin/xread/panels/menu_builder.lua
local Safe = require("xread.core.err").scope("menubuilder")
local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local Screen = require("device").screen
local Repaint = require("xread.uikit.repaint")
local UICommon = require("xread.uikit.ui_common")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local FrameContainer = require("ui/widget/container/framecontainer")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local LeftContainer = require("ui/widget/container/leftcontainer")
local LineWidget = require("ui/widget/linewidget")
local RightContainer = require("ui/widget/container/rightcontainer")
local TextWidget = require("ui/widget/textwidget")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local MenuBuilder = {}
local function no_bar_scroll(body, w, h)
    local ok, ScrollableContainer = Safe.probe(require, "ui/widget/container/scrollablecontainer")
    if not ok or not ScrollableContainer then return nil end
    local NoBar = ScrollableContainer:extend{}; function NoBar:initState()
        ScrollableContainer.initState(self)
        self._v_scroll_bar, self._h_scroll_bar = nil, nil
        self._crop_w, self._crop_h, self._crop_dx = self.dimen.w, self.dimen.h, 0
        self._max_scroll_offset_x = 0
        self._max_scroll_offset_y = math.max(0, self[1]:getSize().h - self.dimen.h)
    end
    return NoBar:new{ dimen = Geom:new{ w = w, h = h }, body }
end
local Divider = Widget:extend{
    line_w = 1, inset_left = 0, inset_right = 0,
    color = Blitbuffer.COLOR_GRAY_D,
}
function Divider:init()
    self.dimen = Geom:new{ w = self.line_w, h = 1 }
end
function Divider:paintTo(bb, x, y)
    local w = math.max(0, self.line_w - self.inset_left - self.inset_right)
    if w > 0 then
        bb:paintRect(x + self.inset_left, y, w, 1, self.color)
    end
end
function MenuBuilder.divider(width, inset_left, inset_right)
    return Divider:new{ line_w = width or 1, inset_left = inset_left or 0, inset_right = inset_right or 0 }
end
function MenuBuilder.new(spec)
    local B = {}
    local inner_w = spec.inner_w
    local content_w = spec.content_w
    local hpad = spec.hpad
    local row_h = spec.row_h
    local faces = spec.faces or {}
    local title = spec.title or {}
    local value_style = spec.value or {}
    local label_w = spec.label_w or math.floor(content_w * (spec.label_ratio or 0.50))
    local ctl_w = spec.ctl_w or math.max(1, content_w - label_w)
    B.label_w, B.ctl_w = label_w, ctl_w
    function B.group_title(text)
        local vg = VerticalGroup:new{ align = "left" }
        local gap_top = title.gap_top or 0
        if gap_top > 0 then vg[#vg + 1] = VerticalSpan:new{ width = gap_top } end
        vg[#vg + 1] = TextWidget:new{ text = text, face = faces.group, bold = true,
            fgcolor = Blitbuffer.COLOR_BLACK, max_width = title.max_width or inner_w }
        local gap_bottom = title.gap_bottom or 0
        if gap_bottom > 0 then vg[#vg + 1] = VerticalSpan:new{ width = gap_bottom } end
        return vg
    end
    --- 卡片内行与行之间的 1px 分隔线（左右各留 hpad）。
    function B.row_line()
        return HorizontalGroup:new{ align = "center",
            HorizontalSpan:new{ width = hpad },
            LineWidget:new{
                dimen = Geom:new{ w = content_w, h = 1 },
                background = Blitbuffer.COLOR_GRAY_D,
            },
            HorizontalSpan:new{ width = hpad },
        }
    end
    function B.card(rows)
        local box = VerticalGroup:new{ align = "left" }
        for i = 1, #rows do
            box[#box + 1] = rows[i]
            if i < #rows then box[#box + 1] = B.row_line() end
        end
        return FrameContainer:new{
            bordersize = 1, color = Blitbuffer.COLOR_GRAY_B, radius = 8,
            padding = 0, margin = 0,
            background = Blitbuffer.COLOR_WHITE,
            width = inner_w,
            box,
        }
    end
    local ParamRow = InputContainer:extend{
        label = nil, value = nil, height = nil,
        callback = nil, arrow = nil, value_face = nil,
        value_bold = nil, selected = false, on_dirty = nil,
    }
    local function style_param_row(row)
        local active = row._pressed == true or row.selected == true
        local fg = active and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK
        if row.label_widget then row.label_widget.fgcolor = fg end
        if row.value_widget then row.value_widget.fgcolor = fg end
        local frame = row[1]
        if frame then
            frame.background = active and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE
        end
    end
    function ParamRow:init()
        self._pressed = false
        local selected = self.selected == true
        local fgcolor = selected and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK
        local label_tw = TextWidget:new{
            text = tostring(self.label or ""), face = faces.row, bold = true,
            max_width = label_w, fgcolor = fgcolor,
        }
        local value_text = tostring(self.value or "")
        if self.arrow then value_text = value_text .. "   ›" end
        local bold = self.value_bold == true
        local value_tw = TextWidget:new{
            text = value_text, face = self.value_face or faces.value,
            bold = bold,
            max_width = ctl_w,
            fgcolor = fgcolor,
        }
        self[1] = FrameContainer:new{
            bordersize = 0, padding = 0, margin = 0,
            background = selected and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE,
            width = inner_w, height = self.height,
            HorizontalGroup:new{ align = "center",
                HorizontalSpan:new{ width = hpad },
                LeftContainer:new{ dimen = Geom:new{ w = label_w, h = self.height }, label_tw },
                RightContainer:new{ dimen = Geom:new{ w = ctl_w, h = self.height }, value_tw },
                HorizontalSpan:new{ width = hpad },
            },
        }
        self.label_widget = label_tw
        self.value_widget = value_tw
        self.dimen = Geom:new{ w = inner_w, h = self.height }
        self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = self.dimen } } }
    end
    function ParamRow:setPressed(pressed)
        pressed = pressed == true
        if self._pressed == pressed then return end
        self._pressed = pressed
        style_param_row(self)
        if self.on_dirty then
            self.on_dirty(self)
        elseif Repaint and type(Repaint.setDirty) == "function" then
            Repaint.setDirty("all", Repaint.panel_mode(), Repaint.region_of(self))
        end
        -- 同 MoreRow：按下瞬间强制把黑底白字刷上屏，避免延迟回调/新面板
        -- 在同一次重绘里把它覆盖掉；松开时不强刷，交给后续正常重绘。
        if pressed then
            local um = package.loaded["ui/uimanager"]
            if um and type(um.forceRePaint) == "function" then
                Safe.safe(function() um:forceRePaint() end)
            end
        end
    end
    function ParamRow:onTap()
        if not self.callback or self._pressed then return true end
        self:setPressed(true)
        local callback = self.callback
        local function finish()
            self:setPressed(false)
            callback()
        end
        if Repaint and type(Repaint.debounce) == "function" then
            Repaint.debounce("param_row_press." .. tostring(self), 0.12, finish)
        else
            finish()
        end
        return true
    end
    function ParamRow:setValue(value)
        self.value = value
        local value_text = tostring(value or "") .. (self.arrow and "   ›" or "")
        if self.value_widget then self.value_widget:setText(value_text) end
    end
    function ParamRow:setLabel(label)
        self.label = label
        if self.label_widget then self.label_widget:setText(tostring(label or "")) end
    end
    function ParamRow:setSelected(selected)
        self.selected = selected == true
        style_param_row(self)
    end
    function ParamRow:paintTo(bb, x, y)
        if not self._pos_logged then
            Safe.safe(function()
                local ok, Autotest = Safe.probe(require, "xread.core.autotest")
                if ok and Autotest and Autotest.enabled() then
                    self._pos_logged = true
                    Autotest.logf("more_row text=%s x=%d y=%d w=%d h=%d",
                        tostring(self.label or ""),
                        math.floor(x + (self.dimen and self.dimen.w or 0) / 2), math.floor(y + self.height / 2),
                        (self.dimen and self.dimen.w or 0), self.height)
                end
            end)
        end
        self._screen_rect = Geom:new{ x = math.floor(x), y = math.floor(y), w = self.dimen.w, h = self.height or self.dimen.h }
        return InputContainer.paintTo(self, bb, x, y)
    end
    B.ParamRow = ParamRow
    function B.row(label, value, on_tap, opts)
        opts = opts or {}
        return ParamRow:new{
            label = label, value = value, height = row_h,
            callback = on_tap, arrow = opts.arrow,
            value_face = opts.value_face, value_bold = opts.value_bold,
            selected = opts.selected, on_dirty = opts.on_dirty,
        }
    end
    function B.ctl_row(label_text, ctl)
        return HorizontalGroup:new{ align = "center",
            HorizontalSpan:new{ width = hpad },
            LeftContainer:new{ dimen = Geom:new{ w = label_w, h = row_h },
                TextWidget:new{
                    text = label_text, face = faces.row, bold = true,
                    max_width = label_w, fgcolor = Blitbuffer.COLOR_BLACK,
                } },
            RightContainer:new{ dimen = Geom:new{ w = ctl_w, h = row_h }, ctl },
            HorizontalSpan:new{ width = hpad },
        }
    end
    B.panel_header = MenuBuilder.panel_header
    B.card_panel = MenuBuilder.card_panel
    return B
end
function MenuBuilder.layout(opts)
    local fullscreen = type(opts) == "table" and opts.fullscreen == true
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local W = (fullscreen or (type(opts) == "table" and opts.edge == true)) and sw or math.min(sw - Screen:scaleBySize(56), Screen:scaleBySize(880))
    local pad = Screen:scaleBySize(fullscreen and 24 or 18)
    local inner_w = W - pad * 2
    local hpad = Screen:scaleBySize(16)
    local content_w = inner_w - 2 * hpad
    local row_h = math.max(Screen:scaleBySize(44), math.min(Screen:scaleBySize(58), math.floor(sh * 0.05)))
    return { sw = sw, sh = sh, W = W, pad = pad,
        inner_w = inner_w, hpad = hpad, content_w = content_w, row_h = row_h,
        face_title = Font:getFace("cfont", 24), face_group = Font:getFace("cfont", 17),
        face_row = Font:getFace("cfont", 19), face_value = Font:getFace("cfont", 18),
        face_hint = Font:getFace("smallinfofont", 14) }
end
function MenuBuilder.panel_header(opts)
    local inner_w = opts.inner_w
    local title_left = opts.title_left or 0
    local title_tw = TextWidget:new{
        text = opts.title or "", face = opts.face_title, bold = true,
        fgcolor = Blitbuffer.COLOR_BLACK,
    }
    local close_w = UICommon.closeButtonSize()
    local close_reserve = opts.close_reserve
    if close_reserve == nil then close_reserve = opts.pad or 0 end
    local right_margin = opts.right_margin or 0
    local stretch = inner_w - title_left - title_tw:getSize().w - close_w
        - close_reserve - right_margin
    if stretch < 0 then stretch = 0 end
    local box = VerticalGroup:new{ align = "left" }
    local top_pad = opts.top_pad or 0
    if top_pad > 0 then box[#box + 1] = VerticalSpan:new{ width = top_pad } end
    local row = HorizontalGroup:new{ align = "center",
        HorizontalSpan:new{ width = title_left }, title_tw, HorizontalSpan:new{ width = stretch },
        UICommon.closeButtonAtEdge(opts.on_close, opts.close_edge or opts.pad or 0, close_w) }
    if right_margin > 0 then row[#row + 1] = HorizontalSpan:new{ width = right_margin } end
    box[#box + 1] = row
    if opts.divider ~= false then
        box[#box + 1] = VerticalSpan:new{ width = opts.gap_top or Screen:scaleBySize(14) }
        local left = opts.line_left or 0
        local right = opts.line_right or 0
        box[#box + 1] = Divider:new{
            line_w = inner_w, inset_left = left, inset_right = right,
        }
        box[#box + 1] = VerticalSpan:new{ width = opts.gap_bottom or 0 }
    elseif (opts.gap_bottom or 0) > 0 then
        box[#box + 1] = VerticalSpan:new{ width = opts.gap_bottom }
    end
    return box
end
function MenuBuilder.card_panel(opts)
    local inner_w, pad, sh = opts.inner_w, opts.pad, opts.sh
    local fullscreen = opts.fullscreen == true
    local vpad = fullscreen and Screen:scaleBySize(12) or pad
    local line_left = opts.line_left or -pad
    local line_right = opts.line_right or -pad
    local header = MenuBuilder.panel_header{
        title = opts.title, inner_w = inner_w, pad = pad,
        face_title = opts.face_title, on_close = opts.on_close,
        title_left = opts.title_left, line_left = line_left,
        line_right = line_right, close_reserve = opts.close_reserve,
        close_edge = opts.close_edge, divider = opts.divider,
        gap_top = opts.gap_top, gap_bottom = opts.gap_bottom,
        top_pad = opts.top_pad, right_margin = opts.right_margin,
    }
    local box = VerticalGroup:new{ align = "left", header, opts.rows }
    local panel_h = opts.panel_h
    local ok_size, body_size = Safe.safe(function() return box:getSize() end)
    if fullscreen then panel_h = sh
    elseif not panel_h then
        panel_h = math.min(sh, ok_size and body_size and (body_size.h + pad * 2 + 2) or math.floor(sh * 0.56))
    end
    local max_body_h = math.max(1, panel_h - vpad * 2)
    local body = box
    if ok_size and body_size and body_size.h > max_body_h then
        local sc = (fullscreen or opts.no_scrollbar) and no_bar_scroll(box, inner_w, max_body_h)
        if not sc then
            local ok_sc, ScrollableContainer = Safe.probe(require, "ui/widget/container/scrollablecontainer")
            if ok_sc and ScrollableContainer then
                sc = ScrollableContainer:new{ dimen = Geom:new{ w = inner_w, h = max_body_h },
                    _show_v_scrollbar = not fullscreen and not opts.no_scrollbar, _show_h_scrollbar = false, box }
            end
        end
        if sc then body = sc end
    end
    local edge = opts.edge == true or fullscreen
    local W = opts.W or inner_w + pad * 2
    local frame = fullscreen and FrameContainer:new{
        bordersize = 0, radius = 0, padding = 0, padding_left = pad, padding_right = pad,
        padding_top = vpad, padding_bottom = vpad,
        background = Blitbuffer.COLOR_WHITE, color = Blitbuffer.COLOR_BLACK, body,
    } or FrameContainer:new{
        bordersize = edge and 0 or 2, radius = edge and 0 or 8, padding = pad,
        background = Blitbuffer.COLOR_WHITE, color = Blitbuffer.COLOR_BLACK, body,
    }
    frame.width, frame.height = W, panel_h
    local base_get_size = FrameContainer.getSize
    frame.getSize = function(self) base_get_size(self); return Geom:new{ w = W, h = panel_h } end
    local Modal = require("xread.uikit.modal")
    return Modal.show{ frame = frame, align = edge and "top" or nil,
        margin = edge and 0 or Screen:scaleBySize(12), on_close = opts.on_close,
        fullscreen_blank_close = fullscreen,
        -- 贴顶/整屏面板不做全屏压暗：无遮罩时上屏/关闭/状态刷新都只覆盖面板矩形，
        -- 避免 dim_backdrop=true 把 show_dimen 置 nil 触发整屏刷新。
        dim_backdrop = not edge,
        bottom_rule = edge and not fullscreen }
end
local SegItem = InputContainer:extend{
    text = nil, key = nil, width = nil, height = nil, active = false, on_tap = nil, invert = false,
}
function SegItem:init()
    self.dimen = Geom:new{ w = self.width, h = self.height }
    self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = self.dimen } } }
    self:buildSeg()
end
function SegItem:buildSeg()
    local on = self.active == true
    local invert = on and self.invert == true
    local tw = TextWidget:new{
        text = tostring(self.text or ""), face = Font:getFace("cfont", 17),
        bold = on, fgcolor = invert and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK,
    }
    local border = on and (invert and 1 or 3) or 1
    local CenterContainer = require("ui/widget/container/centercontainer")
    self[1] = FrameContainer:new{
        bordersize = border, radius = 6,
        background = invert and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE, color = Blitbuffer.COLOR_BLACK,
        width = self.width, height = self.height, padding = 0, margin = 0,
        CenterContainer:new{
            dimen = Geom:new{ w = math.max(1, self.width - border * 2 - 2),
                h = math.max(1, self.height - border * 2 - 2) },
            tw,
        },
    }
end
function SegItem:setActive(is_active)
    is_active = is_active == true
    if self.active == is_active then return end
    self.active = is_active
    self:clear()
    self:buildSeg()
end
function SegItem:onTap()
    if self.on_tap then self.on_tap() end
    return true
end
function SegItem:paintTo(bb, x, y) self._screen_rect = Geom:new{ x = math.floor(x), y = math.floor(y), w = self.dimen.w, h = self.dimen.h }; return InputContainer.paintTo(self, bb, x, y) end
function MenuBuilder.segmented(opts)
    local options = opts.options or {}
    local ctl_w = opts.ctl_w or 1
    local row_h = opts.row_h or 1
    local gap = Screen:scaleBySize(8)
    local seg_w = math.max(Screen:scaleBySize(48),
        math.floor((ctl_w - gap * (#options - 1)) / #options))
    local seg_h = row_h - Screen:scaleBySize(14)
    local group = HorizontalGroup:new{ align = "center" }
    local items = {}
    local function setActive(key)
        for i = 1, #items do
            items[i]:setActive(items[i].key == key)
        end
        local target = opts.target and opts.target() or "all"
        Repaint.setDirty(target, Repaint.panel_mode(), Repaint.region_of(items[1], items[#items]))
    end
    for i, opt in ipairs(options) do
        local item = SegItem:new{
            text = opt.label, key = opt.key,
            width = seg_w, height = seg_h, active = opt.key == opts.current,
            invert = opts.invert == true, on_tap = function() opts.on_pick(opt.key, setActive) end,
        }
        items[#items + 1] = item
        group[#group + 1] = item
        if i < #options then
            group[#group + 1] = HorizontalSpan:new{ width = gap }
        end
    end
    return group
end
function MenuBuilder.show_panel(opts)
    local inner_w, pad, sh = opts.inner_w, opts.pad, opts.sh
    local fullscreen = opts.fullscreen == true
    local vpad = fullscreen and Screen:scaleBySize(12) or pad
    local card_box = VerticalGroup:new{ align = "left" }
    local title_tw = TextWidget:new{ text = opts.title or "", face = opts.face_title,
        bold = true, fgcolor = Blitbuffer.COLOR_BLACK }
    local close_w = UICommon.closeButtonSize()
    local close_btn = UICommon.closeButtonAtEdge(opts.on_close, pad, close_w)
    local stretch = math.max(0, inner_w - title_tw:getSize().w - close_w - pad - (opts.title_extra or 0))
    card_box[#card_box + 1] = HorizontalGroup:new{ align = "center", title_tw,
        HorizontalSpan:new{ width = stretch }, close_btn }
    card_box[#card_box + 1] = opts.rows
    local body = card_box
    local max_body_h = fullscreen and math.max(1, sh - vpad * 2)
        or (sh - pad * 2 - Screen:scaleBySize(48))
    local ok_size, card_size = Safe.safe(function() return card_box:getSize() end)
    if ok_size and card_size and tonumber(card_size.h) and card_size.h > max_body_h then
        local sc = fullscreen and no_bar_scroll(card_box, inner_w, max_body_h)
        if not sc then
            local ok_scroll, ScrollableContainer = Safe.probe(require, "ui/widget/container/scrollablecontainer")
            if ok_scroll and ScrollableContainer then
                sc = ScrollableContainer:new{ dimen = Geom:new{ w = inner_w, h = math.max(1, max_body_h) },
                    _show_v_scrollbar = not fullscreen,
                    _show_h_scrollbar = not fullscreen and not opts.hide_h_scrollbar, card_box }
            end
        end
        if sc then body = sc end
    end
    local sw = Screen:getWidth()
    local frame = fullscreen and FrameContainer:new{
        bordersize = 0, radius = 0, padding = 0, padding_left = pad, padding_right = pad,
        padding_top = vpad, padding_bottom = vpad,
        background = Blitbuffer.COLOR_WHITE, color = Blitbuffer.COLOR_BLACK, body,
    } or FrameContainer:new{
        bordersize = 2, radius = 8, padding = pad,
        background = Blitbuffer.COLOR_WHITE, color = Blitbuffer.COLOR_BLACK, body,
    }
    if fullscreen then
        frame.width, frame.height = sw, sh
        local base_get_size = FrameContainer.getSize
        frame.getSize = function(self) base_get_size(self); return Geom:new{ w = sw, h = sh } end
    end
    local Modal = require("xread.uikit.modal")
    return Modal.show{ frame = frame, on_close = opts.on_close, align = fullscreen and "top" or nil,
        margin = fullscreen and 0 or nil, fullscreen_blank_close = fullscreen,
        dim_backdrop = not fullscreen }
end
return MenuBuilder
