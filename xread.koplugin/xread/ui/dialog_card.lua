-- 统一卡片底座（Dialog Kit 三槽位）——全插件所有「卡」共用的唯一渲染核心。  目的：提示/确认框（MessageBox）与进度卡（ProgressToast）都基于同一个 Card，
-- 视觉只有这一套：白底、2px 细线黑边、圆角；head（标题 + 右上细线 ✕）/ body（msg 主信息浓墨加粗 + note 说明弱化）/ actions（顶部横线 + 按钮等分
-- + 双按钮中间竖线，主按钮加粗、次按钮常规，触摸目标 ≥44px）。夜间交给系统 整屏反色（黑底白字），与其它面板一致。 
-- 为什么卡片本体走容器（FrameContainer + TextWidget）而不是自绘 bb:paintRect： 自绘背景在真机上出现过「框是白的、正文是黑的」半反色；容器路径与其它面板一致。
-- 只有 1~2px 分隔线用 paintRect 画黑（与 2px 边框同路径，夜里自动变白）。  Card 是一个「可原地更新」的 widget：setText() 只改正文并局部重绘，不重建整张卡，
-- 所以进度卡每 150ms 刷一次数字也不会闪；按钮热区由 CardButton 自带（不靠坐标猜测）。  用法： local card = Card:new{
-- title = "失败", msg = "连接超时", note = "（服务器无响应）", buttons = { { text="知道了", bold=true, callback=fn } },
-- show_close = true,          -- 进度卡传 false（过程态，无 ✕） dismissable = true,         -- 点卡片外是否关闭
-- on_close = fn, on_tap = fn, } UIManager:show(card) card:setText("正在下载 42%", nil)   -- 原地更新正文 card:close()
-- card:buttonCenter(i) -> x, y        -- autotest 用：第 i 个按钮中心绝对坐标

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
local OverlapGroup = require("ui/widget/overlapgroup")
local RightContainer = require("ui/widget/container/rightcontainer")
local Screen = Device.screen
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
-- 0.6.99：边框弧度/颜色与 KOReader 原生弹窗（搜索框 InputDialog）对齐——
-- 直接用 Size.radius.window / Size.border.window，原生框就是这两个值。
-- 测试环境可能没有 ui/size，pcall 回退保证单测可跑。
local ok_size, Size = Safe.probe(require, "ui/size")
if not ok_size or type(Size) ~= "table" then Size = nil end
local UICommon = require("xread.ui.ui_common")
-- 纯工具层：折行（card_text）与 autotest 几何观测（card_autotest）已从布局核心拆出。
local CardText = require("xread.ui.card_text")
local CardAutotest = require("xread.ui.card_autotest")
local Repaint = require("xread.xreadui.repaint")
local Timer = require("xread.core.timer")

local M = {}

----------------------------------------------------------------------
-- 全局活动卡注册表：任何时刻屏幕上最多一张 xread 卡片。
--
-- MessageBox 与 ProgressToast 各有自己的 live（生命周期/按钮语义不同），
-- 但「当前在屏的卡」必须全局唯一：否则一张卡 show 出来时另一张还没 close，
-- e-ink 上就是两张卡上下叠着（用户截图：两张「正在缓存到服务器」叠在一起）。
-- 这里只管「谁在屏上」这一件事，业务语义仍由各模块的 live 负责。
----------------------------------------------------------------------
local active = {}   -- [card] = true

function M.track(card)
    if card then active[card] = true end
end
function M.untrack(card)
    if card then active[card] = nil end
end

--- 关掉除 keep 之外所有仍在屏的卡；keep_sticky=true 时保留 sticky 卡
--- （后端不可达这类必须用户处理的卡不能被后台进度卡顶掉）。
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

-- 逻辑尺寸：字号由 Font:getFace 内部 scaleBySize；间距/按钮高度需自己 scaleBySize。
local PAD = 16
local GAP_HEAD = 8
local GAP_MSG_NOTE = 4
local GAP_BODY = 14
local BTN_H = 44              -- 触摸目标 ≥44px（Dialog Kit 约束）
local CARD_RATIO = 0.72
local CARD_MAX = 560
local GAP_TOP = 0.04
local DIVIDER_H = 2
local FACE_TITLE = 19
local FACE_MSG = 19
local FACE_BODY = 17
local FACE_NOTE = 15
local FACE_BTN = 17

-- 只写「白天源色」，夜间交给系统整屏反色自动变黑底白字（二次反色会变回白板）。
local C_BG = Blitbuffer.COLOR_WHITE
local C_FG = Blitbuffer.COLOR_BLACK
-- 0.6.96 样式整改（参考 KOReader 原生 InputDialog / 图3）：
--   · C_LINE     黑色粗线：标题下方分隔线（图3标题下那条黑线）
--   · C_LINE_SUB 浅灰细线：内容与按钮区之间、双按钮之间的分割线（图3那两条浅灰线）
local C_LINE = Blitbuffer.COLOR_BLACK
local C_LINE_SUB = Blitbuffer.COLOR_LIGHT_GRAY

----------------------------------------------------------------------
-- 卡片度量（唯一来源）：MessageBox / ProgressToast / autotest 都从这里取，
-- 不再各写一套常量，也不会再靠 pcall 去问别的模块。
----------------------------------------------------------------------
function M.metrics()
    local sw = Screen:getWidth()
    -- 0.6.99：边框/圆角改用 KOReader 原生 Size（与搜索弹窗 InputDialog 同款）：
    --   radius = Size.radius.window (scaleBySize(7))
    --   border = Size.border.window (scaleBySize(1.5))
    -- 原来写死 radius=12、border=2，和图3搜索框的弧度/线宽对不上。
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

-- 卡片按钮（自带热区）
local CardButton = InputContainer:extend{
    text = nil, width = nil, height = nil, bold = false, callback = nil, host = nil,
}
-- 0.7.38：按钮按下反馈——先反色显示（黑底白字，参考 KOReader 原生菜单选中态），
-- 让 e-ink 真正刷出这一帧后再执行回调；否则「知道了」等按钮一按就关窗，用户看不到反馈。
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
        background = C_BG,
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
    InputContainer.paintTo(self, bb, x, y)
end
function CardButton:setPressed(pressed)
    if self._pressed == pressed then return end
    self._pressed = pressed
    self._bg.background = pressed and C_FG or C_BG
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
    self:setPressed(true)
    local cb = self.callback
    Timer.fire("dialog_card.btn", BTN_PRESS_FEEDBACK_DELAY, function()
        if host then host._button_pressed = false end
        if cb then Safe.safe(cb) end
    end)
    return true
end

-- 分隔线：占位按 width/height，绘制用 x_off/x_ext/y_ext 延伸到边框内侧。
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

-- Card：唯一卡片 widget
local Card = InputContainer:extend{
    title = nil,
    msg = nil,
    note = nil,
    text = nil,
    buttons = nil,
    -- 状态行（可选）：过程态卡插入「横线 + 状态文字」。
    status_line = nil,
    show_close = true,
    dismissable = true,
    on_close = nil,
    on_tap = nil,
    sticky = false,
    full_refresh = false,
    -- toast 用负值把卡片下移到屏幕偏下；nil 时用默认 top_ratio。
    top_ratio = nil,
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
    self.card_w = m.card_w
    self.pad = m.pad
    self.inner_w = m.card_w - m.pad * 2
    self.btn_h = m.btn_h
    self.div_h = m.div_h

    self:_build()
    -- 0.6.99：不在 Card 上注册 Tap（子 widget 优先；在 onGesture 里按卡片矩形判定）。
    self.ges_events = {}
    if Device:hasKeys() then
        self.key_events = { Close = { { Device.input.group.Back } } }
    end
    M.track(self)
end

--- 构建整张卡片 widget 树（首次 init 与 setText 后重建都走这里）
function Card:_build()
    local m = self._m
    local inner_w = self.inner_w
    local face_body = Font:getFace("cfont", FACE_BODY)
    local face_msg = Font:getFace("cfont", FACE_MSG)
    local face_note = Font:getFace("cfont", FACE_NOTE)
    local content = VerticalGroup:new{ align = "center" }

    -- 槽位① head（参考 KOReader 原生 InputDialog / 图3）：
    -- 标题左对齐、加粗，下方一条黑色粗线通栏分隔标题与正文。
    local close_w = UICommon.closeButtonSize()
    local has_title = self.title and self.title ~= ""
    if has_title then
        local title_widget = TextWidget:new{
            text = self.title, face = Font:getFace("cfont", FACE_TITLE), bold = true,
            fgcolor = C_FG, max_width = inner_w - close_w,
        }
        -- 0.6.98：标题行固定占满 inner_w 并贴左，右侧留 close_w 给 ✕。
        local title_h = math.max(title_widget:getSize().h, Screen:scaleBySize(FACE_TITLE + 6))
        local title_row = OverlapGroup:new{
            dimen = Geom:new{ w = inner_w, h = title_h },
            allow_mirroring = false, title_widget,
        }
        title_widget.overlap_offset = { 0, 0 }
        content[#content + 1] = title_row
        content[#content + 1] = VerticalSpan:new{ width = Screen:scaleBySize(GAP_HEAD) }
        -- 标题下黑色粗分割线（图3标题下那条黑线），左右贯穿到边框内侧。
        content[#content + 1] = Divider:new{
            width = inner_w, height = self.div_h, color = C_LINE,
            x_off = -self.pad, x_ext = self.pad * 2,
        }
        content[#content + 1] = VerticalSpan:new{ width = Screen:scaleBySize(GAP_BODY) }
    elseif self.show_close then
        content[#content + 1] = VerticalSpan:new{ width = close_w }
    end

    -- 槽位② body
    local function addLines(str, face, bold)
        local lines = CardText.wrapText(str, face, inner_w)
        for _i, line in ipairs(lines) do
            content[#content + 1] = TextWidget:new{
                text = (line == "" and " " or line), face = face, bold = bold,
                fgcolor = C_FG, max_width = inner_w,
            }
        end
    end
    local main_text = (self.msg and self.msg ~= "") and self.msg or self.text
    if main_text and main_text ~= "" then
        addLines(main_text, (self.msg and self.msg ~= "") and face_msg or face_body,
            self.msg and self.msg ~= "")
    end
    if self.note and self.note ~= "" then
        content[#content + 1] = VerticalSpan:new{ width = Screen:scaleBySize(GAP_MSG_NOTE) }
        addLines(self.note, face_note, false)
    end

    -- 状态行（可选，过程态卡用）：横线分隔，上方是 body 主信息（IP:port），
    -- 下方是状态文字（连接中）。与 actions 的横线同款 Divider，视觉一致。
    if self.status_line and self.status_line ~= "" then
        content[#content + 1] = VerticalSpan:new{ width = Screen:scaleBySize(GAP_BODY) }
        content[#content + 1] = Divider:new{
            width = inner_w, height = self.div_h,
            x_off = -self.pad, x_ext = self.pad * 2,
        }
        content[#content + 1] = VerticalSpan:new{ width = Screen:scaleBySize(GAP_MSG_NOTE) }
        addLines(self.status_line, face_body, false)
    end

    -- 槽位③ actions（0.7.48：按钮横向铺满内宽、纵向铺满第三段，按下整块黑底白字）
    local n_btn = self.buttons and #self.buttons or 0
    self._n_btn = n_btn
    self._action_gap = 0
    self._btn_widths = nil
    self._btn_row_w = nil
    self._btn_row_x = nil
    self._btn_widgets = nil
    self._action_h = nil
    self._btn_center_y = nil
    local action_block
    if n_btn > 0 then
        content[#content + 1] = VerticalSpan:new{ width = Screen:scaleBySize(GAP_BODY) }
    end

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

    -- 标题/正文区保留左右与顶部内边距；有按钮时底部不留白，交给第三段按钮区。
    local top_block = FrameContainer:new{
        bordersize = 0, padding = 0, margin = 0,
        padding_left = m.pad, padding_right = m.pad,
        padding_top = m.pad, padding_bottom = (n_btn > 0) and 0 or m.pad,
        top_layered,
    }

    if n_btn > 0 then
        local action_h = self.btn_h + self.pad * 2
        local action_w = self.card_w
        self._action_h = action_h
        -- HorizontalGroup 只认 center/top/bottom，写 left 会走 else 分支完全不绘制按钮。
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
            local cb = CardButton:new{
                text = btn.text,
                width = w,
                height = action_h,
                bold = btn.bold == true or n_btn == 1,
                host = self,
                callback = function()
                    if btn.callback then Safe.safe(btn.callback) end
                    -- close_on_tap=false 时只收起按钮、不关整张卡（进度卡「确定」）。
                    if btn.close_on_tap ~= false then self:close() end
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
        -- 供 autotest 在首帧前手算按钮中心（卡片顶部到第三段中心的距离，含边框）。
        self._btn_center_y = m.border + m.pad + content_h + self.div_h
            + math.floor(action_h / 2)
    end

    local body = VerticalGroup:new{ align = "left" }
    body[#body + 1] = top_block
    if action_block then body[#body + 1] = action_block end

    local card = FrameContainer:new{
        bordersize = m.border, color = C_LINE,
        background = C_BG, radius = m.radius,
        padding = 0, margin = 0,
        body,
    }
    -- 0.6.98：paintTo 后 frame.dimen 为屏幕绝对坐标，onTap 据此区分卡内/卡外。
    self._card_frame = card
    -- sw/sh 必须在 _build 内重取，否则 CenterContainer 居中会出错。
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local top_ratio = self.top_ratio or m.top_ratio
    self[1] = CenterContainer:new{
        dimen = Geom:new{ x = 0, y = math.floor(-top_ratio * sh), w = sw, h = sh },
        card,
    }
    self._card_w = self.card_w
    self._card_h = body:getSize().h + m.border * 2
end

--- 重建后标脏：高度变化整屏刷去残影，否则局部 ui 刷。
function Card:_redrawAfterRebuild(old_h)
    local mode = (self._card_h ~= old_h) and "full" or "ui"
    UIManager:setDirty("all", mode)
end

--- 原地更新整张卡片内容（检查更新等过程→结果复用同一张卡）。
--- @param opts { title=?, msg=?, text=?, note=?, status_line=?, buttons=?, show_close=? }
function Card:setContent(opts)
    opts = opts or {}
    local old_h = self._card_h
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
    self:_redrawAfterRebuild(old_h)
    return self
end

--- 原地更新正文（进度卡用）：只重建内容并重绘整张卡片，不 new 新 widget。
function Card:setText(msg, note)
    local old_h = self._card_h
    self.msg = msg
    self.note = note
    self.text = nil
    self:_build()
    self:_redrawAfterRebuild(old_h)
    return self
end

--- 第 i 个按钮中心绝对坐标（薄封装，实现在 card_autotest.lua）。
function Card:buttonCenter(i)
    return CardAutotest.buttonCenter(self, i)
end

--- 输出 autotest 几何（btnN=x,y，实现在 card_autotest.lua）。
function Card:reportGeometry(prefix)
    return CardAutotest.reportGeometry(self, prefix)
end

--- 收起按钮行（进度卡点「确定」后卡片变矮、任务继续）。
function Card:hideButtons()
    if not self.buttons or #self.buttons == 0 then return end
    local old_h = self._card_h
    self.buttons = nil
    self:_build()
    self:_redrawAfterRebuild(old_h)
end

--- 0.6.99 点击语义（真正在 onGesture 层拦截，修复 0.6.98 的误触）：
---   KOReader 把手势先 propagate 给子 widget（按钮 / ✕ 各自 range 命中即消费），
---   只有点在按钮外才会回落到 Card:onGesture。这里直接用卡片实体矩形判断：
---   · 卡内（正文/标题/按钮间空白）→ 吞掉，什么都不做；
---   · 卡外 → 只有 dismissable 卡才关闭（=取消）；sticky 卡不因点外取消。
--- 关键：不再走 ges_events.Tap → Event:new("Tap") 二次传播的路子，否则
--- CardButton:onTap 会被无差别触发（详见 init 里 ges_events 的注释）。
function Card:_tapAt(ges)
    -- 按钮反色反馈的短暂等待期内不再响应点外关闭，避免业务回调落到已关闭的卡上。
    if self._button_pressed then return true end
    local frame = self._card_frame
    local pos = ges and ges.pos
    if pos and frame and frame.dimen and frame.dimen.w > 0 then
        if frame.dimen:contains(pos) then
            return true   -- 点卡片内：吞掉，不关闭、不误触按钮
        end
    end
    -- 点卡片外（或拿不到坐标）：沿用 dismissable 语义；
    -- sticky 卡（必须用户明确处理）不因点弹窗外被取消。
    if self.dismissable and not self.sticky then self:close() end
    return true
end

function Card:onGesture(ges)
    return self:_tapAt(ges)
end

-- 兼容旧调用（autotest / 单测直接调 onTap）：KOReader 真实路径已走 onGesture。
function Card:onTap(_arg, ges)
    return self:_tapAt(ges or _arg)
end
function Card:onClose()
    self:close()
    return true
end
function Card:close()
    if self._closed then
        -- 兜底：旧版 Overlay 曾把新卡在 show 前误关（_closed=true 却仍在屏），
        -- 此时按钮/✕ 再走这里会被直接 return，弹窗永远关不掉。只要它确实还在
        -- UIManager 栈里，就强制摘一次；不影响正常已关闭卡（栈里已不存在）。
        if UIManager:isWidgetShown(self) then
            UIManager:close(self, Repaint.full_mode())
        end
        return
    end
    self._closed = true
    M.untrack(self)
    if self.on_close then Safe.safe(self.on_close) end
    Safe.safe(function() Repaint.close(self) end)   -- 0.6.132：close 自带整屏 full
end

M.Card = Card
return M
