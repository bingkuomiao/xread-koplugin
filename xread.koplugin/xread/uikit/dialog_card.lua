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
local BTN_PAD_Y = 8           -- 旧第三段高度基准：仅用于遗留 bottom_fill 记法
local ACTION_H = 56           -- 第三段目标高度（逻辑值；减1px取整误差确保1072屏实测100px）
local CARD_H = 216            -- 所有带按钮的三段式弹窗统一外框高度（逻辑值），正文在中间槽位垂直居中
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
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    return {
        card_w = math.min(math.floor(sw * CARD_RATIO), Screen:scaleBySize(CARD_MAX)),
        card_h = math.min(Screen:scaleBySize(CARD_H), math.floor(sh * 0.42)),
        pad = Screen:scaleBySize(PAD),
        border = Size and Size.border.window or Screen:scaleBySize(2),
        top_ratio = GAP_TOP,
        btn_h = Screen:scaleBySize(BTN_H),
        div_h = Screen:scaleBySize(DIVIDER_H),
        radius = Size and Size.radius.window or Screen:scaleBySize(7),
    }
end
local Parts = UICommon.setupCardParts{ Repaint = Repaint, Timer = Timer, UIManager = UIManager,
    C_BG = C_BG, C_FG = C_FG, C_LINE_SUB = C_LINE_SUB, FACE_BTN = FACE_BTN }
local CardButton = Parts.CardButton
local Divider = Parts.Divider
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
    -- 多阶段弹窗在「检查中有 note → 结果显示无 note → 确认又有 note」间切换时，
    -- 统一外框高度本身已为说明行留好固定槽位；reserve_note 保留为兼容字段。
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
    self._xread_refresh_mode = Repaint.panel_mode()
    self.card_w = m.card_w
    self.pad = m.pad
    self.inner_w = m.card_w - m.pad * 2
    self.btn_h = m.btn_h
    self.div_h = m.div_h
    self._fixed_h = nil
    self:_build()
    self.ges_events = {}
    if Device:hasKeys() then
        self.key_events = { Close = { { Device.input.group.Back } } }
    end
    M.track(self)
end
function Card:_makeHeader()
    local inner_w = self.inner_w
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
    return header, header:getSize().h, close_w, has_title
end
function Card:_makeBody()
    local inner_w = self.inner_w
    local face_body = Font:getFace("cfont", FACE_BODY)
    local face_msg = Font:getFace("cfont", FACE_MSG)
    local face_note = Font:getFace("cfont", FACE_NOTE)
    local body = VerticalGroup:new{ align = self.left_align and "left" or "center" }
    local function addLines(str, face, bold, fgcolor)
        local lines = CardText.wrapText(str, face, inner_w)
        for _i, line in ipairs(lines) do
            local tw = TextWidget:new{
                text = (line == "" and " " or line), face = face, bold = bold,
                fgcolor = fgcolor or C_FG, max_width = inner_w,
            }
            if self.left_align then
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
        -- 兼容预留说明行高度（固定高度布局下仍让提示文字在说明行区域居中）。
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
            width = inner_w, height = self.div_h, color = C_LINE,
            x_off = -self.pad, x_ext = self.pad * 2,
        }
        body[#body + 1] = VerticalSpan:new{ width = Screen:scaleBySize(GAP_MSG_NOTE) }
        addLines(self.status_line, face_body, false)
    end
    return body, body:getSize().h
end
function Card:_makeActions(action_h)
    local n_btn = self.buttons and #self.buttons or 0
    self._n_btn = n_btn
    self._action_gap = 0
    self._btn_widths = nil
    self._btn_row_w = nil
    self._btn_row_x = nil
    self._btn_widgets = nil
    self._action_h = nil
    self._btn_center_y = nil
    if n_btn <= 0 then return nil end
    local m = self._m
    local action_w = self.card_w
    self._action_h = action_h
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
        -- CardButton 的 self._tw 在 CenterContainer 内做垂直/水平居中。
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
        local vl = Divider:new{ width = self.div_h, height = action_h, color = C_LINE }
        local center = bw * i
        vl.overlap_offset = { math.max(0, center - math.floor(self.div_h / 2)), 0 }
        buttons_area[#buttons_area + 1] = vl
    end
    local actions = VerticalGroup:new{ align = "left" }
    actions[#actions + 1] = Divider:new{
        width = action_w, height = self.div_h, color = C_LINE,
    }
    actions[#actions + 1] = buttons_area
    return actions
end
function Card:_makeTopBlock(header, header_h, body, body_h, body_area_h, has_title, n_btn, close_w)
    local m = self._m
    local inner_w = self.inner_w
    local column = VerticalGroup:new{ align = "center" }
    if header_h > 0 then column[#column + 1] = header end
    if n_btn > 0 or self._fixed_h then
        local holder = CenterContainer:new{
            dimen = Geom:new{ w = inner_w, h = math.max(1, body_area_h) },
            body,
        }
        column[#column + 1] = holder
        self._body_holder = holder
    else
        if has_title and body_h > 0 then
            column[#column + 1] = VerticalSpan:new{ width = Screen:scaleBySize(GAP_BODY) }
        end
        if body_h > 0 then column[#column + 1] = body end
        self._body_holder = nil
    end
    local column_h = column:getSize().h
    local top_layered
    if self.show_close then
        local close_mark = UICommon.closeButtonAtEdge(function() self:close() end, 0)
        top_layered = OverlapGroup:new{
            dimen = Geom:new{ w = inner_w, h = column_h },
            allow_mirroring = false,
            column,
            RightContainer:new{
                dimen = Geom:new{ w = inner_w, h = close_w }, close_mark,
            },
        }
    else
        top_layered = OverlapGroup:new{
            dimen = Geom:new{ w = inner_w, h = column_h },
            allow_mirroring = false, column,
        }
    end
    local top_block = FrameContainer:new{
        bordersize = 0, padding = 0, margin = 0,
        padding_left = m.pad, padding_right = m.pad,
        padding_top = m.pad, padding_bottom = (n_btn > 0 and 0 or m.pad),
        top_layered,
    }
    return top_block, column_h
end
function Card:_build()
    local m = self._m
    local inner_w = self.inner_w
    local header, header_h, close_w, has_title = self:_makeHeader()
    local body, body_h = self:_makeBody()
    local n_btn = self.buttons and #self.buttons or 0
    local old_action_h = self.btn_h + Screen:scaleBySize(BTN_PAD_Y) * 2
    local action_h = n_btn > 0 and (Screen:scaleBySize(ACTION_H) - 1) or 0
    -- 旧版第三段压低后通过 bottom_fill 回填总高度；固定高度布局改由正文槽位均分居中，
    -- 这里保留计算仅用于外框高度兼容推导。
    local bottom_fill = n_btn > 0 and math.max(0, self.pad * 2 - Screen:scaleBySize(BTN_PAD_Y) * 2) or 0
    _ = old_action_h + bottom_fill
    if n_btn > 0 and not self._fixed_h then self._fixed_h = m.card_h end
    local fixed_h = self._fixed_h
    local body_area_h
    if n_btn > 0 then
        local base_body = fixed_h - m.border * 2 - m.pad - header_h - self.div_h - action_h
        if base_body < 1 then base_body = 1 end
        self._base_body_area_h = base_body
        body_area_h = math.max(base_body, body_h)
        fixed_h = fixed_h + (body_area_h - base_body)
        self._fixed_h = fixed_h
    elseif fixed_h then
        local base_body = fixed_h - m.border * 2 - m.pad * 2 - header_h
        if base_body < 1 then base_body = 1 end
        self._base_body_area_h = base_body
        body_area_h = math.max(base_body, body_h)
        fixed_h = fixed_h + (body_area_h - base_body)
        self._fixed_h = fixed_h
    else
        self._base_body_area_h = nil
        body_area_h = body_h
    end
    local action_block = self:_makeActions(action_h)
    local top_block = self:_makeTopBlock(header, header_h, body, body_h, body_area_h, has_title, n_btn, close_w)
    local content_h = header_h + (n_btn > 0 and body_area_h or 0)
    if n_btn <= 0 and not self._fixed_h then
        content_h = top_block:getSize().h - m.pad
    end
    self._header_h = header_h
    self._body = body
    self._body_h = body_h
    self._body_area_h = body_area_h
    self._has_title = has_title
    self._top_block = top_block
    self._action_block = action_block
    self._content_h = content_h
    self._action_top = m.pad + content_h
    if n_btn > 0 and action_block then
        self._btn_center_y = m.border + self._action_top + self.div_h + math.floor(action_h / 2)
    end
    local body_root = VerticalGroup:new{ align = "left" }
    body_root[#body_root + 1] = top_block
    if action_block then body_root[#body_root + 1] = action_block end
    self._body_root = body_root
    local card = FrameContainer:new{
        bordersize = m.border, color = C_LINE,
        background = C_BG, radius = m.radius,
        padding = 0, margin = 0,
        body_root,
    }
    self._card_frame = card
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    -- KOReader 的 CenterContainer:paintTo 只使用 dimen.w/h 居中，不会消费 dimen.x/y；
    self[1] = CenterContainer:new{
        dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh },
        card,
    }
    -- 两侧边框像素留在屏上形成残影；内容重建后高度以真实外框为准。
    local ok_frame, frame_size = Safe.safe(function() return self._card_frame:getSize() end)
    local rw = (ok_frame and frame_size and tonumber(frame_size.w)) or (self.card_w + m.border * 2)
    local rh = (ok_frame and frame_size and tonumber(frame_size.h)) or (body_root:getSize().h + m.border * 2)
    rw = math.max(1, math.floor(rw))
    rh = math.max(1, math.floor(rh))
    self._card_w, self._card_h = rw, rh
    -- 不再因为内容/高度变化整屏 full 黑闪。
    local rx = math.floor((sw - rw) / 2)
    local ry = math.floor((sh - rh) / 2)
    self._card_rect = Geom:new{ x = rx, y = ry, w = rw, h = rh }
    -- 上屏/关窗/重建的刷新区域都对齐到卡片真实外框（Overlay 与 Repaint.close 读取）。
    self._xread_refresh_region = self._card_rect
end
function Card:_redrawAfterRebuild(old_h, old_rect, mode)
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
function Card:_clipRegion(x, y, w, h)
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local x1, y1 = math.max(0, math.floor(x)), math.max(0, math.floor(y))
    local x2 = math.min(sw, math.ceil(x + w))
    local y2 = math.min(sh, math.ceil(y + h))
    if x2 <= x1 or y2 <= y1 then return nil end
    return Geom:new{ x = x1, y = y1, w = x2 - x1, h = y2 - y1 }
end
function Card:_bodyRegion()
    local r, m = self._card_rect, self._m
    if not r then return nil end
    return self:_clipRegion(r.x + m.border, r.y + m.border + m.pad + self._header_h,
        self.card_w, self._body_area_h)
end
function Card:_actionRegion()
    local r, m = self._card_rect, self._m
    if not r or not self._action_block then return nil end
    return self:_clipRegion(r.x + m.border, r.y + m.border + self._action_top,
        self.card_w, self.div_h + self._action_h)
end
function Card:_replaceBodyInPlace(new_body, new_body_h)
    if not self._body_holder then return false end
    if new_body_h > self._base_body_area_h then return false end
    self._body_holder[1] = new_body
    self._body = new_body
    self._body_h = new_body_h
    return true
end
function Card:_rebuildActionInPlace(action_h)
    if not self._body_root then return false end
    local old_action = self._action_block
    local new_action = self:_makeActions(action_h)
    if not new_action then return false end
    if old_action then
        self._body_root[2] = new_action
    else
        self._body_root[2] = new_action
    end
    self._action_block = new_action
    local m = self._m
    self._btn_center_y = m.border + self._action_top + self.div_h + math.floor(action_h / 2)
    return true
end
function Card:setContent(opts)
    opts = opts or {}
    local old_h = self._card_h
    local old_rect = self._card_rect
    local old_title, old_show_close = self.title, self.show_close
    local old_msg, old_text, old_note, old_status = self.msg, self.text, self.note, self.status_line
    if opts.title ~= nil then self.title = tostring(opts.title) end
    if opts.msg ~= nil then
        self.msg, self.text = opts.msg, nil
    elseif opts.text ~= nil then
        self.text, self.msg = opts.text, nil
    end
    if opts.keep_note ~= true then self.note = opts.note end
    if opts.keep_status_line ~= true then self.status_line = opts.status_line end
    local buttons_touched = false
    if opts.buttons ~= nil or opts.hide_buttons then
        buttons_touched = true
        self.buttons = opts.hide_buttons and nil or opts.buttons
    end
    if opts.show_close ~= nil then self.show_close = opts.show_close end
    self._button_pressed = false
    local body_changed = old_msg ~= self.msg or old_text ~= self.text
        or old_note ~= self.note or old_status ~= self.status_line
    local header_changed = tostring(old_title or "") ~= tostring(self.title or "")
        or old_show_close ~= self.show_close
    local n_btn = self.buttons and #self.buttons or 0
    local can_inplace = not header_changed and self._fixed_h ~= nil
        and self._card_h == self._fixed_h and self._action_block ~= nil and n_btn > 0
    if can_inplace then
        local changed_body, changed_action = false, false
        if body_changed then
            local new_body, new_body_h = self:_makeBody()
            if not self:_replaceBodyInPlace(new_body, new_body_h) then
                can_inplace = false
            else
                changed_body = true
            end
        end
        if can_inplace and buttons_touched then
            local action_h = Screen:scaleBySize(ACTION_H) - 1
            if not self:_rebuildActionInPlace(action_h) then
                can_inplace = false
            else
                changed_action = true
            end
        end
        if can_inplace then
            local region
            if changed_body then region = self:_bodyRegion() end
            if changed_action then
                local ar = self:_actionRegion()
                region = region and ar and region:combine(ar) or ar or region
            end
            if region then
                Repaint.setDirty(self, "ui", region)
            end
            self._xread_refresh_region = self._card_rect
            return self
        end
    end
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
    local new_body, new_body_h = self:_makeBody()
    local inplace = self._fixed_h ~= nil and self._card_h == self._fixed_h
        and self:_replaceBodyInPlace(new_body, new_body_h)
    if not inplace then
        self:_build()
    end
    -- 进度数字高频刷新保持 ui 省刷新；若换行/换说明导致卡片高度变化，仍按面板清底，
    -- 避免缩小/长高后的旧文字留在底部（与 setContent/hideButtons 同一套残影风险）。
    local mode = (self._card_h ~= old_h) and Repaint.panel_mode() or "ui"
    if inplace then
        local region = self:_bodyRegion()
        if region then Repaint.setDirty(self, mode, region) end
        self._xread_refresh_region = self._card_rect
    else
        self:_redrawAfterRebuild(old_h, old_rect, mode)
    end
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
    self._fixed_h = self._fixed_h or self._card_h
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
    self._xread_card_closed = true
    M.untrack(self)
    if self.on_close then Safe.safe(self.on_close) end
    -- Repaint.close 会取 widget._xread_refresh_region（卡片矩形）与 ui 波形：
    -- 只恢复卡片覆盖的那块，不再整屏 ui 刷新。
    Safe.safe(function() Repaint.close(self) end)
end
M.Card = Card
return M