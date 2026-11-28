-- 统一卡片底座（Dialog Kit 三槽位）——全插件所有「卡」共用的唯一渲染核心。
--
-- 目的：提示/确认框（MessageBox）与进度卡（ProgressToast）都基于同一个 Card，
-- 视觉只有这一套：白底、2px 细线黑边、圆角；head（标题 + 右上细线 ✕）/
-- body（msg 主信息浓墨加粗 + note 说明弱化）/ actions（顶部横线 + 按钮等分
-- + 双按钮中间竖线，主按钮加粗、次按钮常规，触摸目标 ≥44px）。夜间交给系统
-- 整屏反色（黑底白字），与其它面板一致。
--
-- 为什么卡片本体走容器（FrameContainer + TextWidget）而不是自绘 bb:paintRect：
--   自绘背景在真机上出现过「框是白的、正文是黑的」半反色；容器路径与其它面板一致。
--   只有 1~2px 分隔线用 paintRect 画黑（与 2px 边框同路径，夜里自动变白）。
--
-- Card 是一个「可原地更新」的 widget：setText() 只改正文并局部重绘，不重建整张卡，
-- 所以进度卡每 150ms 刷一次数字也不会闪；按钮热区由 CardButton 自带（不靠坐标猜测）。
--
-- 用法：
--   local card = Card:new{
--       title = "失败", msg = "连接超时", note = "（服务器无响应）",
--       buttons = { { text="知道了", bold=true, callback=fn } },
--       show_close = true,          -- 进度卡传 false（过程态，无 ✕）
--       dismissable = true,         -- 点卡片外是否关闭
--       on_close = fn, on_tap = fn,
--   }
--   UIManager:show(card)
--   card:setText("正在下载 42%", nil)   -- 原地更新正文
--   card:close()
--   card:buttonCenter(i) -> x, y        -- autotest 用：第 i 个按钮中心绝对坐标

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
local UICommon = require("xread/ui_common")

local M = {}

-- 逻辑尺寸：字号由 Font:getFace 内部 scaleBySize；间距/按钮高度需自己 scaleBySize。
local PAD = 16
local GAP_HEAD = 8
local GAP_MSG_NOTE = 4
local GAP_BODY = 14
local BTN_H = 44              -- 触摸目标 ≥44px（Dialog Kit 约束）
local CARD_RATIO = 0.72
local CARD_MAX = 560
local GAP_TOP = 0.04
local CARD_RADIUS = 12
local DIVIDER_H = 2
local FACE_TITLE = 19
local FACE_MSG = 19
local FACE_BODY = 17
local FACE_NOTE = 15
local FACE_BTN = 17

-- 只写「白天源色」，夜间交给系统整屏反色自动变黑底白字（二次反色会变回白板）。
local C_BG = Blitbuffer.COLOR_WHITE
local C_FG = Blitbuffer.COLOR_BLACK
local C_LINE = Blitbuffer.COLOR_BLACK

----------------------------------------------------------------------
-- 卡片度量（唯一来源）：MessageBox / ProgressToast / autotest 都从这里取，
-- 不再各写一套常量，也不会再靠 pcall 去问别的模块。
----------------------------------------------------------------------
function M.metrics()
    local sw = Screen:getWidth()
    return {
        card_w = math.min(math.floor(sw * CARD_RATIO), Screen:scaleBySize(CARD_MAX)),
        pad = Screen:scaleBySize(PAD),
        border = 2,
        top_ratio = GAP_TOP,
        btn_h = Screen:scaleBySize(BTN_H),
        div_h = Screen:scaleBySize(DIVIDER_H),
        radius = CARD_RADIUS,
    }
end

----------------------------------------------------------------------
-- 文字换行：按像素宽贪心折行（提示文案都很短，够用）
----------------------------------------------------------------------
local function utf8Chars(s)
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

local function measure(text, face, bold)
    local ok, w = pcall(function()
        return TextWidget:new{ text = text, face = face, bold = bold }:getSize().w
    end)
    return ok and tonumber(w) or (tonumber(#text) or 0) * 10
end

local function wrapText(text, face, max_w)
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
            for _j, ch in ipairs(utf8Chars(para)) do
                local cand = cur .. ch
                if cur ~= "" and measure(cand, face) > max_w then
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

----------------------------------------------------------------------
-- 卡片按钮（自带热区）
----------------------------------------------------------------------
local CardButton = InputContainer:extend{
    text = nil, width = nil, height = nil, bold = false, callback = nil,
}
function CardButton:init()
    local tw = TextWidget:new{
        text = self.text or "",
        face = Font:getFace("cfont", FACE_BTN),
        bold = self.bold,
        fgcolor = C_FG,
        max_width = math.max(1, self.width - Screen:scaleBySize(12)),
    }
    self[1] = CenterContainer:new{
        dimen = Geom:new{ w = self.width, h = self.height }, tw,
    }
    self.dimen = Geom:new{ w = self.width, h = self.height }
    self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = self.dimen } } }
end
function CardButton:onTap()
    if self.callback then pcall(self.callback) end
    return true
end

----------------------------------------------------------------------
-- 分隔线（按钮栏顶部横线 / 双按钮之间竖线）
----------------------------------------------------------------------
local Divider = Widget:extend{ width = nil, height = nil, dimen = nil }
function Divider:init()
    self.dimen = Geom:new{ w = self.width or 1, h = self.height or 1 }
end
function Divider:paintTo(bb, x, y)
    bb:paintRect(x, y, self.dimen.w, self.dimen.h, C_LINE)
end

----------------------------------------------------------------------
-- Card：唯一卡片 widget
----------------------------------------------------------------------
local Card = InputContainer:extend{
    title = nil,
    msg = nil,
    note = nil,
    text = nil,
    buttons = nil,
    -- 状态行（可选）：在 body 与按钮栏之间插入「横线 + 状态文字」。
    -- 用于过程态卡（如「连接中」）：横线上方是主信息（IP:port），下方是状态（连接中）。
    status_line = nil,
    show_close = true,
    dismissable = true,
    on_close = nil,
    on_tap = nil,
    sticky = false,
    full_refresh = false,
    _miuread_transient = true,
    _miuread_modal_surface = true,
}

function Card:init()
    if self.sticky then self._miuread_transient = false end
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
    self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = self.full_dimen } } }
    if Device:hasKeys() then
        self.key_events = { Close = { { Device.input.group.Back } } }
    end
end

--- 构建整张卡片 widget 树（首次 init 与 setText 后重建都走这里）
function Card:_build()
    local m = self._m
    local inner_w = self.inner_w
    local face_body = Font:getFace("cfont", FACE_BODY)
    local face_msg = Font:getFace("cfont", FACE_MSG)
    local face_note = Font:getFace("cfont", FACE_NOTE)
    local content = VerticalGroup:new{ align = "center" }

    -- 槽位① head
    local close_w = UICommon.closeButtonSize()
    local has_title = self.title and self.title ~= ""
    if has_title then
        content[#content + 1] = TextWidget:new{
            text = self.title, face = Font:getFace("cfont", FACE_TITLE), bold = true,
            fgcolor = C_FG, max_width = inner_w - close_w,
        }
        content[#content + 1] = VerticalSpan:new{ width = Screen:scaleBySize(GAP_HEAD) }
    elseif self.show_close then
        content[#content + 1] = VerticalSpan:new{ width = close_w }
    end

    -- 槽位② body
    local function addLines(str, face, bold)
        local lines = wrapText(str, face, inner_w)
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
        content[#content + 1] = Divider:new{ width = inner_w, height = self.div_h }
        content[#content + 1] = VerticalSpan:new{ width = Screen:scaleBySize(GAP_MSG_NOTE) }
        addLines(self.status_line, face_body, false)
    end

    -- 槽位③ actions
    local n_btn = self.buttons and #self.buttons or 0
    self._n_btn = n_btn
    if n_btn > 0 then
        content[#content + 1] = VerticalSpan:new{ width = Screen:scaleBySize(GAP_BODY) }
        content[#content + 1] = Divider:new{ width = inner_w, height = self.div_h }
        local row = HorizontalGroup:new{ align = "center" }
        local bw = math.floor(inner_w / n_btn)
        self._bw = bw
        self._btn_widgets = {}
        for i = 1, n_btn do
            local btn = self.buttons[i]
            local cb = CardButton:new{
                text = btn.text,
                width = (i == n_btn) and (inner_w - bw * (n_btn - 1)) or bw,
                height = self.btn_h,
                bold = btn.bold == true or n_btn == 1,
                callback = function()
                    if btn.callback then pcall(btn.callback) end
                    self:close()
                end,
            }
            row[#row + 1] = cb
            self._btn_widgets[i] = cb
        end
        local actions = row
        if n_btn > 1 then
            local vl = Divider:new{ width = self.div_h, height = self.btn_h }
            vl.overlap_offset = { bw - math.floor(self.div_h / 2), 0 }
            actions = OverlapGroup:new{
                dimen = Geom:new{ w = inner_w, h = self.btn_h },
                allow_mirroring = false, row, vl,
            }
        end
        content[#content + 1] = actions
    end

    local content_h = content:getSize().h
    self._content_h = content_h
    local holder = CenterContainer:new{
        dimen = Geom:new{ w = inner_w, h = content_h }, content,
    }

    local layered
    if self.show_close then
        local close_mark = UICommon.closeButtonAtEdge(function() self:close() end, 0)
        layered = OverlapGroup:new{
            dimen = Geom:new{ w = inner_w, h = content_h },
            allow_mirroring = false,
            holder,
            RightContainer:new{
                dimen = Geom:new{ w = inner_w, h = close_w }, close_mark,
            },
        }
    else
        layered = OverlapGroup:new{
            dimen = Geom:new{ w = inner_w, h = content_h },
            allow_mirroring = false, holder,
        }
    end

    local card = FrameContainer:new{
        bordersize = m.border, color = C_LINE,
        background = C_BG, radius = m.radius,
        padding = m.pad, margin = 0,
        layered,
    }
    -- 注意：sw/sh 必须在这里重新取。init() 里的 local sw/sh 作用域不覆盖 _build()，
    -- 曾经漏掉 sw 导致 CenterContainer 的 dimen.w=nil → 居中算出 -card_w/2，卡片贴左被裁。
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self[1] = CenterContainer:new{
        dimen = Geom:new{ x = 0, y = math.floor(-m.top_ratio * sh), w = sw, h = sh },
        card,
    }
    self._card_w = self.card_w
    self._card_h = content_h + m.pad * 2 + m.border * 2
end

--- 原地更新正文（进度卡用）：只重建内容并重绘整张卡片，不 new 新 widget。
function Card:setText(msg, note)
    self.msg = msg
    self.note = note
    self.text = nil
    self:_build()
    UIManager:setDirty(self, "ui")
    return self
end

--- 第 i 个按钮中心的绝对坐标（autotest / 点击锚点）。
--- 用与布局一致的手算公式，不依赖 widget.dimen.x/y（布局前它是相对值）。
function Card:buttonCenter(i)
    local m = self._m
    local n = self._n_btn or 0
    if not self._btn_widgets or i < 1 or i > n then return nil end
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local card_top = math.floor(-m.top_ratio * sh + (sh - self._card_h) / 2)
    local bw = math.floor(self.inner_w / n)
    local bx = math.floor((sw - self.card_w) / 2 + m.pad + bw * (i - 1) + bw / 2)
    local by = card_top + m.pad + self._content_h - math.floor(self.btn_h / 2)
    return bx, by
end

--- 输出 autotest 几何（两种标签都保留，兼容原有用例）。
--- 每个按钮单独一行 btnN=x,y —— 用例用 grep btn1= 精确取第 1 个按钮。
function Card:reportGeometry(prefix)
    if not os.getenv("XREAD_AUTOTEST") then return end
    local n = self._n_btn or 0
    if n <= 0 then return end
    -- 进度卡保持原有的锚点习惯：只打「等待」命中点，不打 box_geom，
    -- 避免干扰用例里 grep box_geom btn1= 取最后一条的断言。
    if prefix == "progress" then
        local wx, wy = self:buttonCenter(n)
        if wx then
            print(string.format("[XREAD_AUTOTEST] progress_card_wait_hit x=%d y=%d", wx, wy))
        end
    else
        for i = 1, n do
            local bx, by = self:buttonCenter(i)
            print(string.format("[XREAD_AUTOTEST] box_geom n_btn=%d card=%dx%d top=%d btn%d=%d,%d",
                n, self.card_w, self._card_h,
                math.floor(-self._m.top_ratio * Screen:getHeight() + (Screen:getHeight() - self._card_h) / 2),
                i, bx, by))
        end
    end
    pcall(function() io.stdout:flush() end)
end

--- 收起按钮行（进度卡点「确定」后卡片变矮、任务继续）。
function Card:hideButtons()
    if not self.buttons or #self.buttons == 0 then return end
    self.buttons = nil
    self:_build()
    UIManager:setDirty(self, "ui")
end

function Card:onTap()
    if self.dismissable then self:close() end
    return true
end
function Card:onClose()
    self:close()
    return true
end
function Card:close()
    if self._closed then return end
    self._closed = true
    if self.on_close then pcall(self.on_close) end
    pcall(function() UIManager:close(self) end)
end

M.Card = Card
return M
