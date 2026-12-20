-- xread.koplugin/xread/ui/menu_builder.lua
--
-- 背景：feature_book_settings 与 feature_menus 各自复制了一套「分组标题 / 分隔线 /
-- 卡片 / 标签+取值行 / 标签+自定义控件行」。8 行滑窗检测出 76 个共同窗口，分布在
-- 三个函数里（showBookSettingsPanel、showSettings、showCacheManage），三份只差
-- label 列宽、标题间距和取值颜色。这里收成一份，几何与配色仍由调用方传入，
-- 渲染结果与复制前保持一致。
--
-- 只抽「纯版式」，不碰业务：点击回调、选中态、取值格式化仍由调用方决定。
local Safe = require("xread.core.err").scope("menubuilder")
local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local Screen = require("device").screen
local Repaint = require("xread.xreadui.repaint")
local UICommon = require("xread.ui.ui_common")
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
--- 贯通分割线：固定 1px 高，左右内缩仍保持整行宽度，避免被布局容器吃掉。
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
--- 供菜单行分隔线复用：1px 浅灰线，可指定左右内缩。
function MenuBuilder.divider(width, inset_left, inset_right)
    return Divider:new{
        line_w = width or 1,
        inset_left = inset_left or 0,
        inset_right = inset_right or 0,
    }
end
--- 创建一套版式零件。
-- spec 必填：inner_w / content_w / hpad / row_h
-- spec 可选：
--   label_w / ctl_w   直接指定列宽；不传则按 label_ratio（默认 0.50）计算
--   faces             { group=, row=, value= }
--   title             { color=, gap_top=, gap_bottom=, max_width= }
--   value             { color=, bold= }   bold=true 时允许行内 value_bold 加粗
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
    --- 分组标题：上留白 + 粗体小标题 + 下留白。
    function B.group_title(text)
        local vg = VerticalGroup:new{ align = "left" }
        vg[#vg + 1] = VerticalSpan:new{ width = title.gap_top or 0 }
        vg[#vg + 1] = TextWidget:new{
            text = text,
            face = faces.group,
            bold = true,
            -- 0.7.69：弹窗内非提示类文字统一纯黑（提示/说明小字仍由调用方用灰色）。
            fgcolor = Blitbuffer.COLOR_BLACK,
            max_width = title.max_width or inner_w,
        }
        if (title.gap_bottom or 0) > 0 then
            vg[#vg + 1] = VerticalSpan:new{ width = title.gap_bottom }
        end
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
    --- 圆角白底卡片：rows 之间自动插分隔线。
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
    --- 一行「左侧标签 + 右侧取值」，可点。取值右对齐。
    local ParamRow = InputContainer:extend{
        label = nil, value = nil, height = nil,
        callback = nil, arrow = nil, value_face = nil,
        value_bold = nil, selected = false,
    }
    function ParamRow:init()
        local label_tw = TextWidget:new{
            text = tostring(self.label or ""), face = faces.row, bold = true,
            max_width = label_w, fgcolor = Blitbuffer.COLOR_BLACK,
        }
        local value_text = tostring(self.value or "")
        if self.arrow then value_text = value_text .. "   ›" end
        local bold = self.value_bold == true
        local value_tw = TextWidget:new{
            text = value_text, face = self.value_face or faces.value,
            bold = bold,
            max_width = ctl_w,
            fgcolor = Blitbuffer.COLOR_BLACK,
        }
        self[1] = FrameContainer:new{
            bordersize = 0, padding = 0, margin = 0,
            background = self.selected and Blitbuffer.COLOR_GRAY_D or Blitbuffer.COLOR_WHITE,
            width = inner_w, height = self.height,
            HorizontalGroup:new{ align = "center",
                HorizontalSpan:new{ width = hpad },
                LeftContainer:new{ dimen = Geom:new{ w = label_w, h = self.height }, label_tw },
                RightContainer:new{ dimen = Geom:new{ w = ctl_w, h = self.height }, value_tw },
                HorizontalSpan:new{ width = hpad },
            },
        }
        self.value_widget = value_tw
        self.dimen = Geom:new{ w = inner_w, h = self.height }
        self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = self.dimen } } }
    end
    function ParamRow:onTap()
        if self.callback then self.callback() end
        return true
    end
    -- 0.7.98：支持只更新行右侧取值文本（不改整行尺寸），供状态类开关原地刷新。
    function ParamRow:setValue(value)
        self.value = value
        local value_text = tostring(value or "")
        if self.arrow then value_text = value_text .. "   ›" end
        if self.value_widget then self.value_widget:setText(value_text) end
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
        return InputContainer.paintTo(self, bb, x, y)
    end
    B.ParamRow = ParamRow
    --- 参数行快捷构造。
    function B.row(label, value, on_tap, opts)
        opts = opts or {}
        return ParamRow:new{
            label = label, value = value, height = row_h,
            callback = on_tap, arrow = opts.arrow,
            value_face = opts.value_face, value_bold = opts.value_bold,
            selected = opts.selected,
        }
    end
    --- 一行「左侧标签 + 右侧自定义控件」（分段按钮、加减器等）。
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
    -- 面板外壳也挂到实例上，调用方只需持有 MenuBuilder.new 的返回值。
    B.panel_header = MenuBuilder.panel_header
    B.card_panel = MenuBuilder.card_panel
    return B
end
-- 返回 sw/sh/W/pad/inner_w/hpad/content_w/row_h 与五档 face；
-- 版式零件仍由调用方按 label_ratio / title / value 组合。
function MenuBuilder.layout()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local W = math.min(sw - Screen:scaleBySize(56), Screen:scaleBySize(880))
    local pad = Screen:scaleBySize(18)
    local inner_w = W - pad * 2
    local hpad = Screen:scaleBySize(16)
    local content_w = inner_w - 2 * hpad
    local row_h = math.max(Screen:scaleBySize(44),
        math.min(Screen:scaleBySize(58), math.floor(sh * 0.05)))
    return {
        sw = sw, sh = sh, W = W, pad = pad,
        inner_w = inner_w, hpad = hpad, content_w = content_w, row_h = row_h,
        face_title = Font:getFace("cfont", 22),
        face_group = Font:getFace("cfont", 15),
        face_row = Font:getFace("cfont", 17),
        face_value = Font:getFace("cfont", 16),
        face_hint = Font:getFace("smallinfofont", 13),
    }
end
--- 统一标题行：标题 + 右上关闭 + 可选贯通浅色分割线。
-- opts: title, inner_w, pad, face_title, on_close
--       title_left/line_left/line_right 用于贴边面板的左右内缩
--       close_reserve 关闭按钮热区需要预留的宽度（默认 pad）
--       close_edge 关闭按钮热区向右侧多留的宽度
--       right_margin 关闭按钮再向右留的空白（无外壳 padding 的贴边页用）
--       top_pad 标题行上方留白（无外壳 padding 的贴边页用）
--       divider=false 可关闭分割线；gap_top/gap_bottom 控制线上下留白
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
        HorizontalSpan:new{ width = title_left },
        title_tw, HorizontalSpan:new{ width = stretch },
        UICommon.closeButtonAtEdge(opts.on_close, opts.close_edge or opts.pad or 0, close_w) }
    if right_margin > 0 then
        row[#row + 1] = HorizontalSpan:new{ width = right_margin }
    end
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
--- 贴边/居中信息面板：统一标题、分割线、滚动、白底与 Modal 外壳。
-- opts: title, rows, inner_w, pad, sh, face_title, on_close
--       W（面板宽度）、edge（true = 顶部贴边无边框）、panel_h（可选固定高度）
function MenuBuilder.card_panel(opts)
    local inner_w, pad, sh = opts.inner_w, opts.pad, opts.sh
    -- 0.6.229：标题下分割线要贯通面板左右边缘。FrameContainer 的内容区本来
    -- 左右各缩进 pad，分割线用负 inset 画回到面板边框内侧。
    local line_left = opts.line_left
    if line_left == nil then line_left = -pad end
    local line_right = opts.line_right
    if line_right == nil then line_right = -pad end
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
    if not panel_h then
        panel_h = ok_size and body_size and (body_size.h + pad * 2 + 2)
            or math.floor(sh * 0.56)
        panel_h = math.min(sh, panel_h)
    end
    local max_body_h = math.max(1, panel_h - pad * 2)
    local body = box
    if ok_size and body_size and body_size.h > max_body_h then
        local ok_sc, ScrollableContainer = Safe.probe(require, "ui/widget/container/scrollablecontainer")
        if ok_sc and ScrollableContainer then
            body = ScrollableContainer:new{
                dimen = Geom:new{ w = inner_w, h = max_body_h },
                _show_v_scrollbar = true,
                _show_h_scrollbar = false,
                box,
            }
        end
    end
    local edge = opts.edge == true
    local W = opts.W or inner_w + pad * 2
    local frame = FrameContainer:new{
        bordersize = edge and 0 or 2, radius = edge and 0 or 8,
        padding = pad,
        background = Blitbuffer.COLOR_WHITE, color = Blitbuffer.COLOR_BLACK,
        body,
    }
    frame.width, frame.height = W, panel_h
    local base_get_size = FrameContainer.getSize
    frame.getSize = function(self)
        base_get_size(self)
        return Geom:new{ w = W, h = panel_h }
    end
    local Modal = require("xread.xreadui.modal")
    return Modal.show{
        frame = frame,
        align = edge and "top" or nil,
        margin = edge and 0 or Screen:scaleBySize(12),
        on_close = opts.on_close,
    }
end
-- opts: options={{key,label}}, current, on_pick(key,setActive), ctl_w, row_h
-- opts.target() 返回本次局部刷新目标，默认 "all"。
-- Button 的粗体与边框在 init 时定死、改不了，所以自绘一个同样式的按钮。
local SegItem = InputContainer:extend{
    text = nil, key = nil, width = nil, height = nil, active = false, on_tap = nil,
}
function SegItem:init()
    self.dimen = Geom:new{ w = self.width, h = self.height }
    self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = self.dimen } } }
    self:buildSeg()
end
function SegItem:buildSeg()
    local tw = TextWidget:new{
        text = tostring(self.text or ""), face = Font:getFace("cfont", 15),
        bold = self.active == true, fgcolor = Blitbuffer.COLOR_BLACK,
    }
    local border = self.active and 3 or 1
    local CenterContainer = require("ui/widget/container/centercontainer")
    self[1] = FrameContainer:new{
        bordersize = border, radius = 6,
        background = Blitbuffer.COLOR_WHITE, color = Blitbuffer.COLOR_BLACK,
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
        Repaint.setDirty(target, Repaint.panel_mode())
    end
    for i, opt in ipairs(options) do
        local item = SegItem:new{
            text = opt.label, key = opt.key,
            width = seg_w, height = seg_h, active = opt.key == opts.current,
            on_tap = function() opts.on_pick(opt.key, setActive) end,
        }
        items[#items + 1] = item
        group[#group + 1] = item
        if i < #options then
            group[#group + 1] = HorizontalSpan:new{ width = gap }
        end
    end
    return group
end
--- 统一面板外壳：标题 + 右上关闭 + 可滚动正文 + 黑框圆角白底 + Modal。
-- opts: title, rows, inner_w, pad, sh, face_title, on_close。
function MenuBuilder.show_panel(opts)
    local inner_w, pad, sh = opts.inner_w, opts.pad, opts.sh
    local card_box = VerticalGroup:new{ align = "left" }
    local title_tw = TextWidget:new{
        text = opts.title or "", face = opts.face_title, bold = true,
        fgcolor = Blitbuffer.COLOR_BLACK,
    }
    local close_w = UICommon.closeButtonSize()
    local stretch = inner_w - title_tw:getSize().w - close_w - (opts.title_extra or 0)
    if stretch < 0 then stretch = 0 end
    card_box[#card_box + 1] = HorizontalGroup:new{ align = "center",
        title_tw, HorizontalSpan:new{ width = stretch },
        UICommon.closeButtonAtEdge(opts.on_close, pad, close_w) }
    card_box[#card_box + 1] = opts.rows
    local body = card_box
    local max_body_h = sh - pad * 2 - Screen:scaleBySize(48)
    local ok_size, card_size = Safe.safe(function() return card_box:getSize() end)
    if ok_size and card_size and tonumber(card_size.h) and card_size.h > max_body_h then
        local ok_scroll, ScrollableContainer = Safe.probe(require, "ui/widget/container/scrollablecontainer")
        if ok_scroll and ScrollableContainer then
            body = ScrollableContainer:new{
                dimen = Geom:new{ w = inner_w, h = math.max(1, max_body_h) },
                _show_v_scrollbar = true,
                _show_h_scrollbar = not opts.hide_h_scrollbar,
                card_box,
            }
        end
    end
    local frame = FrameContainer:new{
        bordersize = 2, radius = 8, padding = pad,
        background = Blitbuffer.COLOR_WHITE, color = Blitbuffer.COLOR_BLACK,
        body,
    }
    local Modal = require("xread.xreadui.modal")
    return Modal.show{ frame = frame, on_close = opts.on_close }
end
return MenuBuilder
