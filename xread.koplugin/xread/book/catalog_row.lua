-- xread.koplugin/xread/book/catalog_row.lua
-- 0.8.54：从 book/catalog_view 拆出的目录章节行；内部依赖由 setup 注入，零内部 require。
local Blitbuffer = require("ffi/blitbuffer"); local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer"); local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange"); local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan"); local InputContainer = require("ui/widget/container/inputcontainer")
local TextWidget = require("ui/widget/textwidget"); local Widget = require("ui/widget/widget")
local _ = require("gettext")
local M = {}
local scaled, ChapterNo, Repaint
function M.setup(deps)
    deps = deps or {}; scaled, ChapterNo, Repaint = deps.scaled, deps.ChapterNo, deps.Repaint
    return M
end
local ChapterRow = InputContainer:extend{
    text = nil, width = nil, height = nil, gap = 0,
    chapter_index = nil,      -- 对应 chapters 的真实下标，供局部刷新查状态
    is_current = false, is_selected = false, cache_state = nil, callback = nil,
}
-- 目录行五态高对比源色：在读/聚焦/正在下/已缓存/普通，夜间反色后层次不变，均与 0xDD 底板拉开。
function ChapterRow:colors()
    if self.is_current then
        return Blitbuffer.COLOR_GRAY_5, Blitbuffer.COLOR_WHITE, Blitbuffer.COLOR_BLACK
    end
    if self.is_selected then
        return Blitbuffer.COLOR_GRAY_9, Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_GRAY_3
    end
    if self.cache_state == "active" then
        return Blitbuffer.COLOR_GRAY_7, Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_GRAY_2
    end
    if self.cache_state == "cached" then
        return Blitbuffer.COLOR_GRAY_B, Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_GRAY_7
    end
    return Blitbuffer.COLOR_WHITE, Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_GRAY_9
end
-- 状态变化时就地重建行内容（供局部刷新调用，避免整页重建黑闪）。 只重建 widget 树，不改 dimen/ges_events，所以不影响焦点与点击。
function ChapterRow:rebuild()
    local pad = scaled(12)
    local bg, fg, border = self:colors()
    local is_cur, is_focus = self.is_current, self.is_selected
    local is_active = (not is_cur and not is_focus) and self.cache_state == "active"
    local is_cached = (not is_cur and not is_focus) and self.cache_state == "cached"
    local box_w = math.max(scaled(20), self.width)
    local box_h = math.max(scaled(20), self.height - self.gap)
    local no_text, title_text = ChapterNo.split(self.text)
    if title_text == "" then title_text = no_text end
    -- 章节号：当前章放大；四种状态各用本态前景色（当前白字，其余黑字），普通章号加深到 0x44。
    local no_face = Font:getFace("tfont", scaled(is_cur and 17 or 14))
    local title_face = Font:getFace("cfont", scaled(15))
    local no_fg = (is_cur or is_focus or is_active or is_cached) and fg or Blitbuffer.COLOR_GRAY_4
    -- 状态用底色 + 边框 + 字重区分：当前/聚焦/下载中粗体，已缓存常规字重。
    local emphasis = is_cur or is_focus or is_active
    -- 右侧标记：只有当前章「在读」；聚焦/active/cached 无标签。
    local mark_text = is_cur and _("在读") or nil
    -- 章节号不设 max_width，取自然宽度，保证「第121章」完整显示。
    local no_widget = TextWidget:new{
        text = no_text, face = no_face, bold = emphasis, fgcolor = no_fg,
    }
    local no_w = no_widget:getSize().w
    local gap_no_title = scaled(6)
    local gap_title_mark = scaled(4)
    local mark_widget = mark_text and TextWidget:new{
        text = mark_text, face = Font:getFace("cfont", scaled(12)),
        bold = true, fgcolor = fg,
    } or nil
    local mark_w = mark_widget and mark_widget:getSize().w or 0
    -- 标题可用宽度：右侧先给「在读」留出自然宽度，避免标题挤掉标签。
    local title_max = box_w - 2 - 2 * pad - no_w - mark_w - gap_no_title - gap_title_mark
    local title_widget = TextWidget:new{
        text = title_text, face = title_face,
        bold = emphasis, fgcolor = fg,
        max_width = math.max(1, title_max),
    }
    local title_w = title_widget:getSize().w
    local row = HorizontalGroup:new{
        align = "center",
        no_widget,
        HorizontalSpan:new{ width = gap_no_title },
        title_widget,
    }
    if mark_widget then
        -- 「在读」右对齐：标题左侧留白 = 剩余空间，把标签顶到行右边缘； 标题短时留白大，长时留白自动收敛，始终贴右且不与标题重叠。
        local filler = math.max(0, title_max - title_w)
        row[#row + 1] = HorizontalSpan:new{ width = filler }
        row[#row + 1] = HorizontalSpan:new{ width = gap_title_mark }
        row[#row + 1] = mark_widget
    end
    local content = row
    -- 左侧指示条：只有当前章有（唯一带指示条 + 「在读」的状态）。 active 已回退为单一焦点（中灰底+粗字），不再有指示条。
    if is_cur then
        local bar_w = scaled(4)
        local bar_h = math.floor(box_h * 0.62)
        local indicator = Widget:new{ dimen = Geom:new{ w = bar_w, h = bar_h } }
        function indicator:paintTo(bb, x, y)
            bb:paintRect(x, y, bar_w, bar_h, fg)
        end
        content = HorizontalGroup:new{
            align = "center",
            indicator,
            HorizontalSpan:new{ width = scaled(2) },
            row,
        }
    end
    local tw_h = math.max(no_widget:getSize().h, title_widget:getSize().h)
    self.frame = FrameContainer:new{
        bordersize = 1, color = border, radius = scaled(6),
        margin = 0, padding = 0,
        padding_left = pad, padding_right = pad,
        padding_top = math.max(0, math.floor((box_h - tw_h) / 2)),
        padding_bottom = 0,
        background = bg,
        width = box_w, height = box_h,
        content,
    }
    self[1] = self.frame
end
function ChapterRow:init()
    self:rebuild()
    self.dimen = Geom:new{ w = self.width, h = self.height }
    self.ges_events = {
        Tap = { GestureRange:new{ ges = "tap", range = self.dimen } },
    }
end
-- 状态变化时就地更新：state 为 "active"/"cached"/nil。 返回 true 表示状态确实变了（调用方据此决定是否刷这一行）。
function ChapterRow:refreshCacheState(state)
    if self.cache_state == state then return false end
    self.cache_state = state
    self:rebuild()
    return true
end
function ChapterRow:onTap()
    if self.callback then self.callback() end
    return true
end
function ChapterRow:onFocus()
    -- 普通章聚焦时切到独立聚焦态（0x99 底 + 0x33 边框）；在读/已选/下载中/已缓存保持自身状态。
    local special = self.is_current or self.is_selected
        or self.cache_state == "active" or self.cache_state == "cached"
    if not special then
        self.frame.background = Blitbuffer.COLOR_GRAY_9
        self.frame.color = Blitbuffer.COLOR_GRAY_3
        Repaint.setDirty(self, "ui")
    end
    return true
end
function ChapterRow:onUnfocus()
    local bg, _, border = self:colors()
    self.frame.background = bg
    self.frame.color = border
    Repaint.setDirty(self, "ui")
    return true
end
M.ChapterRow = ChapterRow; return M