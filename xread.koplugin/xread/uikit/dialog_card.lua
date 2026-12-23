-- 统一卡片底座（Dialog Kit 三槽位）——全插件所有「卡」共用的唯一渲染核心。  目的：提示/确认框（MessageBox）与进度卡（ProgressToast）都基于同一个 Card，
-- 视觉只有这一套：白底、2px 细线黑边、圆角；head（标题 + 右上细线 ✕）/ body（msg 主信息浓墨加粗 + note 说明弱化）/ actions（顶部横线 + 按钮等分
local Safe = require("xread.core.err").scope("dialogcard")
local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local InputContainer = require("ui/widget/container/inputcontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local OverlapGroup = require("ui/widget/overlapgroup")
local RightContainer = require("ui/widget/container/rightcontainer")
local Screen = Device.screen
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local ok_size, Size = Safe.probe(require, "ui/size")
if not ok_size or type(Size) ~= "table" then Size = nil end
local UICommon = require("xread.uikit.ui_common")
local CardText = {}
--- 把 UTF-8 字符串拆成单字符数组（中文按 3 字节、emoji 按 4 字节处理）。
function CardText.utf8Chars(s)
    local out = {}
    local i, n = 1, #s
    while i <= n do
        local b = s:byte(i)
        local len = 1
        if b >= 0xF0 then len = 4
        elseif b >= 0xE0 then len = 3
        elseif b >= 0xC0 then len = 2 end
        out[#out + 1] = s:sub(i, i + len - 1)
        i = i + len
    end
    return out
end
--- 用 TextWidget 实测文本像素宽；失败时退回按字节数粗估（不会因测量异常而不折行）。
function CardText.measure(text, face, bold)
    local ok, w = Safe.safe(function()
        return TextWidget:new{ text = text, face = face, bold = bold }:getSize().w
    end)
    return ok and tonumber(w) or (tonumber(#text) or 0) * 10
end
--- 按最大宽度把文本折成行数组（保留空行；中文按整字折，不会切断 UTF-8）。
function CardText.wrapText(text, face, max_w)
    local lines = {}
    local paras = {}
    for para in (tostring(text or "") .. "\n"):gmatch("([^\n]*)\n") do
        paras[#paras + 1] = para
    end
    if #paras == 0 then paras = { "" } end
    for _i, para in ipairs(paras) do
        if para == "" then
            lines[#lines + 1] = ""
        else
            local cur = ""
            for _j, ch in ipairs(CardText.utf8Chars(para)) do
                local cand = cur .. ch
                if cur ~= "" and CardText.measure(cand, face) > max_w then
                    lines[#lines + 1] = cur
                    cur = ch
                else
                    cur = cand
                end
            end
            if cur ~= "" then lines[#lines + 1] = cur end
        end
    end
    return lines
end
local CardAutotest = require("xread.uikit.card_autotest")
local Repaint = require("xread.uikit.repaint")
local Timer = require("xread.core.timer")
local M = {}
local active = {}   -- [card] = true
function M.track(card)
    if card then active[card] = true end
end
function M.untrack(card)
    if card then active[card] = nil end
end
function M.dismissAll(keep, keep_sticky)
    local victim = {}
    for card in pairs(active) do
        if card ~= keep and not card._closed then
            if not (keep_sticky and card.sticky) then
                victim[#victim + 1] = card
            end
        end
    end
    for _, card in ipairs(victim) do
        Safe.safe(function() card:close() end)
    end
    return #victim
end
local PAD = 16
local GAP_HEAD = 8
local GAP_MSG_NOTE = 4
local GAP_BODY = 14
local BTN_H = 44              -- 触摸目标 ≥44px（Dialog Kit 约束）
local BTN_PAD_Y = 8           -- 旧第三段高度基准：用于保持弹窗总高不变
local ACTION_H = 56           -- 第三段目标高度（逻辑值；减1px取整误差确保1072屏实测100px）
local CARD_RATIO = 0.72
local CARD_MAX = 560
local GAP_TOP = 0.04
local DIVIDER_H = 2
local FACE_TITLE = 19
local FACE_MSG = 19
local FACE_BODY = 17
local FACE_NOTE = 15
local FACE_BTN = 17
local C_BG = Blitbuffer.COLOR_WHITE
local C_FG = Blitbuffer.COLOR_BLACK
local C_LINE = Blitbuffer.COLOR_BLACK
local C_LINE_SUB = Blitbuffer.COLOR_LIGHT_GRAY
function M.metrics()
    local sw = Screen:getWidth()
    return {
        card_w = math.min(math.floor(sw * CARD_RATIO), Screen:scaleBySize(CARD_MAX)),
        pad = Screen:scaleBySize(PAD),
        border = Size and Size.border.window or Screen:scaleBySize(2),
        top_ratio = GAP_TOP,
        btn_h = Screen:scaleBySize(BTN_H),
        div_h = Screen:scaleBySize(DIVIDER_H),
        radius = Size and Size.radius.window or Screen:scaleBySize(7),
    }
end
local CardButton = InputContainer:extend{
    text = nil, width = nil, height = nil, bold = false, callback = nil, host = nil, immediate = false,
    corner = "both", corner_radius = 0,
}
local BTN_PRESS_FEEDBACK_DELAY = 0.18
function CardButton:init()
    self._pressed = false
    self._tw = TextWidget:new{
        text = self.text or "",
        face = Font:getFace("cfont", FACE_BTN),
        bold = self.bold,
        fgcolor = C_FG,
        max_width = math.max(1, self.width - Screen:scaleBySize(12)),
    }
    self._bg = FrameContainer:new{
        bordersize = 0, padding = 0, margin = 0,
        -- 0.7.51：按钮常态不铺白底，避免盖住 Card 的圆角描边；按下时由 paintTo 按底部圆角绘制黑底。
        background = nil,
        width = self.width, height = self.height,
        CenterContainer:new{
            dimen = Geom:new{ w = self.width, h = self.height }, self._tw,
        },
    }
    self[1] = self._bg
    self.dimen = Geom:new{ w = self.width, h = self.height }
    self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = self.dimen } } }
end
function CardButton:paintTo(bb, x, y)
    self._abs_x, self._abs_y = x, y
    if self._pressed then
        local w, h = self.dimen.w, self.dimen.h
        local r = math.max(0, math.min(self.corner_radius or 0, math.floor(h / 2)))
        if r > 0 and self.corner ~= "none" then
            local paint_rounded = Blitbuffer.isColor8(C_FG) and bb.paintRoundedRect or bb.paintRoundedRectRGB32
            paint_rounded(bb, x, y, w, h, C_FG, r)
            bb:paintRect(x, y, w, h - r, C_FG)
            if self.corner == "left" then
                bb:paintRect(x + w - r, y + h - r, r, r, C_FG)
            elseif self.corner == "right" then
                bb:paintRect(x, y + h - r, r, r, C_FG)
            end
        else
            bb:paintRect(x, y, w, h, C_FG)
        end
    end
    InputContainer.paintTo(self, bb, x, y)
end
function CardButton:setPressed(pressed)
    if self._pressed == pressed then return end
    self._pressed = pressed
    self._tw.fgcolor = pressed and C_BG or C_FG
    local host = self.host
    if host then
        local rect = (self._abs_x and self._abs_y)
            and Geom:new{ x = self._abs_x, y = self._abs_y, w = self.width, h = self.height }
            or nil
        Repaint.setDirty(host, "ui", rect)
        UIManager:forceRePaint()
    end
end
function CardButton:onTap()
    local host = self.host
    if self._pressed or (host and host._button_pressed) then return true end
    if host then host._button_pressed = true end
    local cb = self.callback
    if self.immediate then
        if cb then Safe.safe(cb) end
        if host then host._button_pressed = false end
        return true
    end
    self:setPressed(true)
    Timer.fire("dialog_card.btn", BTN_PRESS_FEEDBACK_DELAY, function()
        if host then host._button_pressed = false end
        if cb then Safe.safe(cb) end
    end)
    return true
end
local Divider = Widget:extend{ width = nil, height = nil, dimen = nil, color = nil,
                               x_off = nil, x_ext = nil, y_ext = nil }
function Divider:init()
    self.dimen = Geom:new{ w = self.width or 1, h = self.height or 1 }
    self.color = self.color or C_LINE_SUB   -- 默认浅灰细线
end
function Divider:paintTo(bb, x, y)
    bb:paintRect(
        x + (self.x_off or 0), y,
        self.dimen.w + (self.x_ext or 0),
        self.dimen.h + (self.y_ext or 0),
        self.color)
end
local Card = InputContainer:extend{
    title = nil,
    msg = nil,
    note = nil,
    text = nil,
    buttons = nil,
    status_line = nil,
    show_close = true,
    dismissable = true,
    on_close = nil,
    on_tap = nil,
    sticky = false,
    full_refresh = false,
    left_align = false,
    top_ratio = nil,
    -- 0.7.95：为单行说明（note）预留固定高度。检查更新等复用同一张卡的
    -- 多阶段弹窗在「检查中有 note → 结果显示无 note → 确认又有 note」间切换时，
    -- 正文高度不再随 note 有无变化，卡片矩形/落点保持完全一致，避免 e-ink 重影。
    reserve_note = false,
    _xread_owned = true,
    _xread_transient = true,
    _xread_modal_surface = true,
}
function Card:init()
    if self.sticky then self._xread_transient = false end
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.full_dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self.dimen = self.full_dimen
    local m = M.metrics()
    self._m = m
    -- 0.7.72：弹窗卡片统一按面板清底模式记录；setContent/hideButtons 重建时用
    -- [partial] 擦净旧按钮/旧文案，关闭时 Repaint.close 也沿用同一模式。
    self._xread_refresh_mode = Repaint.panel_mode()
    self.card_w = m.card_w
    self.pad = m.pad
    self.inner_w = m.card_w - m.pad * 2
    self.btn_h = m.btn_h
    self.div_h = m.div_h
    self:_build()
    self.ges_events = {}
    if Device:hasKeys() then
        self.key_events = { Close = { { Device.input.group.Back } } }
    end
    M.track(self)
end
function Card:_build()
    local m = self._m
    local inner_w = self.inner_w
    local face_body = Font:getFace("cfont", FACE_BODY)
    local face_msg = Font:getFace("cfont", FACE_MSG)
    local face_note = Font:getFace("cfont", FACE_NOTE)
    local header = VerticalGroup:new{ align = "center" }
    local close_w = UICommon.closeButtonSize()
    local has_title = self.title and self.title ~= ""
    if has_title then
        local title_widget = TextWidget:new{
            text = self.title, face = Font:getFace("cfont", FACE_TITLE), bold = true,
            fgcolor = C_FG, max_width = inner_w - close_w,
        }
        local title_h = math.max(title_widget:getSize().h, Screen:scaleBySize(FACE_TITLE + 6))
        local title_row = OverlapGroup:new{
            dimen = Geom:new{ w = inner_w, h = title_h },
            allow_mirroring = false, title_widget,
        }
        title_widget.overlap_offset = { 0, 0 }
        header[#header + 1] = title_row
        header[#header + 1] = VerticalSpan:new{ width = Screen:scaleBySize(GAP_HEAD) }
        header[#header + 1] = Divider:new{
            width = inner_w, height = self.div_h, color = C_LINE,
            x_off = -self.pad, x_ext = self.pad * 2,
        }
    elseif self.show_close then
        header[#header + 1] = VerticalSpan:new{ width = close_w }
    end
    local header_h = header:getSize().h
    local body = VerticalGroup:new{ align = self.left_align and "left" or "center" }
    local function addLines(str, face, bold, fgcolor)
        local lines = CardText.wrapText(str, face, inner_w)
        for _i, line in ipairs(lines) do
            local tw = TextWidget:new{
                text = (line == "" and " " or line), face = face, bold = bold,
                fgcolor = fgcolor or C_FG, max_width = inner_w,
            }
            if self.left_align then
                -- 0.7.69：Wi-Fi 信息等卡片内容按行左对齐（旧实现 Centered 居中排版）。
                body[#body + 1] = LeftContainer:new{
                    dimen = Geom:new{ w = inner_w, h = tw:getSize().h }, tw,
                }
            else
                body[#body + 1] = tw
            end
        end
    end
    local note_reserve = 0
    if self.reserve_note and not (self.note and self.note ~= "") then
        -- 没有 note 的阶段保留同样总高度，但把预留空白上下均分，保证可见主文案垂直居中。
        local note_probe = TextWidget:new{ text = " ", face = face_note, max_width = inner_w }
        note_reserve = Screen:scaleBySize(GAP_MSG_NOTE) + note_probe:getSize().h
        body[#body + 1] = VerticalSpan:new{ width = math.floor(note_reserve / 2) }
    end
    local main_text = (self.msg and self.msg ~= "") and self.msg or self.text
    if main_text and main_text ~= "" then
        addLines(main_text, (self.msg and self.msg ~= "") and face_msg or face_body,
            self.msg and self.msg ~= "")
    end
    if self.note and self.note ~= "" then
        body[#body + 1] = VerticalSpan:new{ width = Screen:scaleBySize(GAP_MSG_NOTE) }
        addLines(self.note, face_note, false, Blitbuffer.COLOR_GRAY_5)
    elseif note_reserve > 0 then
        body[#body + 1] = VerticalSpan:new{ width = note_reserve - math.floor(note_reserve / 2) }
    end
    if self.status_line and self.status_line ~= "" then
        body[#body + 1] = VerticalSpan:new{ width = Screen:scaleBySize(GAP_BODY) }
        body[#body + 1] = Divider:new{
            width = inner_w, height = self.div_h,
            x_off = -self.pad, x_ext = self.pad * 2,
        }
        body[#body + 1] = VerticalSpan:new{ width = Screen:scaleBySize(GAP_MSG_NOTE) }
        addLines(self.status_line, face_body, false)
    end
    local body_h = body:getSize().h
    local n_btn = self.buttons and #self.buttons or 0
    self._n_btn = n_btn
    self._action_gap = 0
    self._btn_widths = nil
    self._btn_row_w = nil
    self._btn_row_x = nil
    self._btn_widgets = nil
    self._action_h = nil
    self._btn_center_y = nil
    local btn_pad = Screen:scaleBySize(BTN_PAD_Y)
    local old_action_h = self.btn_h + btn_pad * 2
    local action_h = n_btn > 0 and (Screen:scaleBySize(ACTION_H) - 1) or 0
    local delta = n_btn > 0 and math.max(0, old_action_h - action_h) or 0
    local bottom_fill = n_btn > 0 and math.max(0, self.pad * 2 - btn_pad * 2) or 0
    local body_top, body_bottom = 0, 0
    if n_btn > 0 then
        local region_h = bottom_fill + body_h + delta
        if has_title then region_h = region_h + Screen:scaleBySize(GAP_BODY) end
        body_top = math.floor((region_h - body_h) / 2)
        body_bottom = region_h - body_h - body_top
    else
        body_top = has_title and Screen:scaleBySize(GAP_BODY) or 0
        body_bottom = self.pad
    end
    local content = VerticalGroup:new{ align = self.left_align and "left" or "center" }
    if header_h > 0 then content[#content + 1] = header end
    if body_top > 0 then content[#content + 1] = VerticalSpan:new{ width = body_top } end
    if body_h > 0 then content[#content + 1] = body end
    local content_h = content:getSize().h
    self._content_h = content_h
    local holder = CenterContainer:new{
        dimen = Geom:new{ w = inner_w, h = content_h }, content,
    }
    local top_layered
    if self.show_close then
        local close_mark = UICommon.closeButtonAtEdge(function() self:close() end, 0)
        top_layered = OverlapGroup:new{
            dimen = Geom:new{ w = inner_w, h = content_h },
            allow_mirroring = false,
            holder,
            RightContainer:new{
                dimen = Geom:new{ w = inner_w, h = close_w }, close_mark,
            },
        }
    else
        top_layered = OverlapGroup:new{
            dimen = Geom:new{ w = inner_w, h = content_h },
            allow_mirroring = false, holder,
        }
    end
    local top_block = FrameContainer:new{
        bordersize = 0, padding = 0, margin = 0,
        padding_left = m.pad, padding_right = m.pad,
        padding_top = m.pad, padding_bottom = body_bottom,
        top_layered,
    }
    local action_block
    if n_btn > 0 then
        local action_w = self.card_w
        self._action_h = action_h
        self._action_top = m.pad + content_h + body_bottom
        local row = HorizontalGroup:new{ align = "center" }
        local bw = math.max(1, math.floor(action_w / n_btn))
        self._bw = bw
        self._btn_widgets = {}
        local widths = {}
        local row_w = 0
        for i = 1, n_btn do
            local btn = self.buttons[i]
            local w = (i == n_btn)
                and math.max(1, action_w - bw * (n_btn - 1))
                or bw
            widths[i] = w
            row_w = row_w + w
            local corner = (n_btn == 1) and "both"
                or (i == 1 and "left" or (i == n_btn and "right" or "none"))
            local cb = CardButton:new{
                text = btn.text,
                width = w,
                height = action_h,
                bold = btn.bold == true or n_btn == 1,
                corner = corner,
                corner_radius = math.max(0, m.radius - m.border),
                host = self,
                immediate = btn.immediate == true,
                callback = function()
                    if btn.callback then Safe.safe(btn.callback) end
                    if btn.close_on_tap ~= false then
                        self:close()
                        if btn.immediate then UIManager:forceRePaint() end
                    end
                end,
            }
            row[#row + 1] = cb
            self._btn_widgets[i] = cb
        end
        self._btn_widths = widths
        self._btn_row_w = row_w
        self._btn_row_x = 0
        local buttons_area = OverlapGroup:new{
            dimen = Geom:new{ w = action_w, h = action_h },
            allow_mirroring = false, row,
        }
        for i = 1, n_btn - 1 do
            local vl = Divider:new{ width = self.div_h, height = action_h }
            local center = bw * i
            vl.overlap_offset = { math.max(0, center - math.floor(self.div_h / 2)), 0 }
            buttons_area[#buttons_area + 1] = vl
        end
        local actions = VerticalGroup:new{ align = "left" }
        actions[#actions + 1] = Divider:new{
            width = action_w, height = self.div_h,
        }
        actions[#actions + 1] = buttons_area
        action_block = actions
        self._btn_center_y = m.border + self._action_top + self.div_h
            + math.floor(action_h / 2)
    end
    local body_root = VerticalGroup:new{ align = "left" }
    body_root[#body_root + 1] = top_block
    if action_block then body_root[#body_root + 1] = action_block end
    local card = FrameContainer:new{
        bordersize = m.border, color = C_LINE,
        background = C_BG, radius = m.radius,
        padding = 0, margin = 0,
        body_root,
    }
    self._card_frame = card
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    -- KOReader 的 CenterContainer:paintTo 只使用 dimen.w/h 居中，不会消费 dimen.x/y；
    -- 所以卡片实际落点是整屏居中，旧实现把 -top_ratio*sh 算进 _card_rect 与实际错位。
    self[1] = CenterContainer:new{
        dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh },
        card,
    }
    -- 0.7.81：_card_rect 必须取 FrameContainer 的真实外框（含左右/上下 bordersize）。
    -- 旧实现用 self.card_w（不含左右边框），关闭时刷新区域比实际卡片窄 2*border，
    -- 两侧边框像素留在屏上形成残影；内容重建后高度以真实外框为准。
    local ok_frame, frame_size = Safe.safe(function() return self._card_frame:getSize() end)
    local rw = (ok_frame and frame_size and tonumber(frame_size.w)) or (self.card_w + m.border * 2)
    local rh = (ok_frame and frame_size and tonumber(frame_size.h)) or (body_root:getSize().h + m.border * 2)
    rw = math.max(1, math.floor(rw))
    rh = math.max(1, math.floor(rh))
    self._card_w, self._card_h = rw, rh
    -- 0.7.68：记录卡片在屏上的绝对矩形，供局部刷新（_redrawAfterRebuild）使用，
    -- 不再因为内容/高度变化整屏 full 黑闪。
    -- 0.7.73：必须按 paintTo 的真实落点（无 top_ratio 偏移）记；否则刷新区域整体上移
    -- 约 58px，卡片底部旧按钮/旧边框会留在屏上（升级弹窗「取消」残影）。
    local rx = math.floor((sw - rw) / 2)
    local ry = math.floor((sh - rh) / 2)
    self._card_rect = Geom:new{ x = rx, y = ry, w = rw, h = rh }
    -- 上屏/关窗/重建的刷新区域都对齐到卡片真实外框（Overlay 与 Repaint.close 读取）。
    self._xread_refresh_region = self._card_rect
end
function Card:_redrawAfterRebuild(old_h, old_rect, mode)
    -- 0.7.68：只重绘卡片自身区域（旧尺寸 ∪ 新尺寸），避免整屏 full 黑闪。
    -- 0.7.72：结构性重建（setContent / hideButtons）传 panel_mode，PW3 上清掉旧按钮
    -- 残影；高频进度文字刷新（setText）仍走 ui，避免每轮进度都触发重清底。
    local rect = self._card_rect and self._card_rect:copy() or nil
    if old_rect then
        rect = rect and old_rect:combine(rect) or old_rect:copy()
    end
    if rect then
        local pad = 4
        local sw, sh = Screen:getWidth(), Screen:getHeight()
        local x = math.max(0, rect.x - pad)
        local y = math.max(0, rect.y - pad)
        local x2 = math.min(sw, rect.x + rect.w + pad)
        local y2 = math.min(sh, rect.y + rect.h + pad)
        rect = Geom:new{
            x = x, y = y,
            w = math.max(1, x2 - x), h = math.max(1, y2 - y),
        }
    end
    -- target="all"：底层一起重画缓冲，卡片变矮/变高时旧像素不会残留；
    -- 第三参 region：e-ink 只刷新卡片所占区域。
    Repaint.setDirty("all", mode or "ui", rect)
    -- 0.7.80：重建后卡片高度可能变化；关闭时 Repaint.close 读的是
    -- _xread_refresh_region，必须同步为最新卡片矩形，否则关窗只擦旧尺寸区域，
    -- 新卡片多出的上下边缘会留在屏上（升级弹窗/检查更新残影）。
    self._xread_refresh_region = self._card_rect
end
function Card:setContent(opts)
    opts = opts or {}
    local old_h = self._card_h
    local old_rect = self._card_rect
    if opts.title ~= nil then self.title = tostring(opts.title) end
    if opts.msg ~= nil then
        self.msg, self.text = opts.msg, nil
    elseif opts.text ~= nil then
        self.text, self.msg = opts.text, nil
    end
    if opts.keep_note ~= true then self.note = opts.note end
    if opts.keep_status_line ~= true then self.status_line = opts.status_line end
    if opts.buttons ~= nil or opts.hide_buttons then
        self.buttons = opts.hide_buttons and nil or opts.buttons
    end
    if opts.show_close ~= nil then self.show_close = opts.show_close end
    self._button_pressed = false
    self:_build()
    self:_redrawAfterRebuild(old_h, old_rect, Repaint.panel_mode())
    return self
end
function Card:setText(msg, note)
    local old_h = self._card_h
    local old_rect = self._card_rect
    self.msg = msg
    self.note = note
    self.text = nil
    self:_build()
    -- 进度数字高频刷新保持 ui 省刷新；若换行/换说明导致卡片高度变化，仍按面板清底，
    -- 避免缩小/长高后的旧文字留在底部（与 setContent/hideButtons 同一套残影风险）。
    local mode = (self._card_h ~= old_h) and Repaint.panel_mode() or "ui"
    self:_redrawAfterRebuild(old_h, old_rect, mode)
    return self
end
function Card:buttonCenter(i)
    return CardAutotest.buttonCenter(self, i)
end
function Card:reportGeometry(prefix)
    return CardAutotest.reportGeometry(self, prefix)
end
function Card:hideButtons()
    if not self.buttons or #self.buttons == 0 then return end
    local old_h = self._card_h
    local old_rect = self._card_rect
    self.buttons = nil
    self:_build()
    self:_redrawAfterRebuild(old_h, old_rect, Repaint.panel_mode())
end
function Card:_tapAt(ges)
    if self._button_pressed then return true end
    local frame = self._card_frame
    local pos = ges and ges.pos
    if pos and frame and frame.dimen and frame.dimen.w > 0 then
        if frame.dimen:contains(pos) then
            return true   -- 点卡片内：吞掉，不关闭、不误触按钮
        end
    end
    if self.dismissable and not self.sticky then self:close() end
    return true
end
function Card:onGesture(ges)
    return self:_tapAt(ges)
end
function Card:onTap(_arg, ges)
    return self:_tapAt(ges or _arg)
end
function Card:onClose()
    -- 0.7.68：block_back（进度卡）禁用返回键收卡：任务仍在跑，只允许「取消 / 等待」。
    if self.block_back then return true end
    self:close()
    return true
end
function Card:close()
    if self._closed then
        if UIManager:isWidgetShown(self) then
            UIManager:close(self, "ui", self._xread_refresh_region)
        end
        return
    end
    self._closed = true
    M.untrack(self)
    if self.on_close then Safe.safe(self.on_close) end
    -- Repaint.close 会取 widget._xread_refresh_region（卡片矩形）与 ui 波形：
    -- 只恢复卡片覆盖的那块，不再整屏 ui 刷新。
    Safe.safe(function() Repaint.close(self) end)
end
M.Card = Card
return M
