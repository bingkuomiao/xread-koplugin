-- 卡片 autotest 几何适配层：从 dialog_card.lua 拆出的测试专用逻辑。  自动演验收靠 stdout 里的锚点来点击卡片按钮，本模块负责：
--   · buttonCenter(card, i) —— 第 i 个按钮中心的绝对坐标；
--   · reportGeometry(card, prefix) —— 打印 box_geom / progress_card_wait_hit 锚点。 
-- 之所以和布局核心分开：这些是「测试观测口」，用与布局一致的手算公式而不依赖 widget.dimen（布局前是相对值），逻辑独立、只在 XREAD_AUTOTEST 下生效，
-- 不宜混进只管渲染的 Card。Card 上保留同名薄封装，外部调用方式完全不变。

local Autotest = require("xread.core.autotest")
local Screen = require("device").screen

local M = {}

--- 第 i 个按钮中心的绝对坐标（与 Card:_build 的等分布局同一套公式）。
--- @param card 卡片对象，需含 _m / _n_btn / _btn_widgets / inner_w / card_w /
---             _card_h / _content_h / btn_h 字段（由 Card:_build 填充）。
function M.buttonCenter(card, i)
    local m = card._m
    local n = card._n_btn or 0
    if not card._btn_widgets or i < 1 or i > n then return nil end
    -- 首帧画完之后按钮 widget 的 dimen 就是屏幕绝对坐标，直接用它。 手算公式假设「卡片垂直居中 + top_ratio 偏移」，但 Card 的 CenterContainer
    -- 只贡献高度、x/y 会被 Widget:paintTo 重写成 (0,0)，偏移实际不生效； 内容行数不同的卡片（进度卡）因此偏了 169px，点击全落空。
    local wd = card._btn_widgets[i] and card._btn_widgets[i].dimen
    if wd and wd.x and wd.y and wd.w and wd.h and wd.w > 0 and wd.y > 0 then
        return math.floor(wd.x + wd.w / 2), math.floor(wd.y + wd.h / 2)
    end
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local card_top = math.floor(-m.top_ratio * sh + (sh - card._card_h) / 2)
    -- 0.7.48：单/双按钮都铺满第三段（边框内侧整宽），按钮行从卡片内左边缘起排。
    local row_x = card._btn_row_x or 0
    local widths = card._btn_widths
    local bw_center = 0
    if widths then
        for k = 1, i do
            local wk = widths[k] or 0
            if k == i then bw_center = bw_center + wk / 2
            else bw_center = bw_center + wk end
        end
    else
        local bw = math.floor(card.card_w / n)
        bw_center = bw * (i - 0.5)
    end
    local bx = math.floor((sw - card.card_w) / 2 + row_x + bw_center)
    local by = card_top + (card._btn_center_y
        or (m.border + m.pad + card._content_h + math.floor(card.btn_h / 2)))
    return bx, by
end

--- 输出 autotest 几何。两种 prefix：
---   "msgbox"    —— 每个按钮一行 box_geom n_btn/card/top/btnN=，用例 grep btn1=；
---   "progress"  —— 只打「等待」命中点 progress_card_wait_hit，不打 box_geom
---                  （避免干扰用例里 grep box_geom btn1= 取最后一条的断言）。
function M.reportGeometry(card, prefix)
    if not Autotest.enabled() then return end
    local n = card._n_btn or 0
    if n <= 0 then return end
    if prefix == "progress" then
        local wx, wy = M.buttonCenter(card, n)
        if wx then
            Autotest.logf("progress_card_wait_hit x=%d y=%d", wx, wy)
        end
    else
        for i = 1, n do
            local bx, by = M.buttonCenter(card, i)
            Autotest.logf("box_geom n_btn=%d card=%dx%d top=%d btn%d=%d,%d",
                n, card.card_w, card._card_h,
                math.floor(-card._m.top_ratio * Screen:getHeight() + (Screen:getHeight() - card._card_h) / 2),
                i, bx, by)
        end
    end
    Autotest.flush()
end

return M
