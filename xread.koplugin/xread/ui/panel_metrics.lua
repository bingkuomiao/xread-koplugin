-- 贴边卡片面板的版式度量（0.6.280）。
--
-- 「加载管理」和「关于本机」两个面板原来各自抄了同一段 12 行度量：
-- pad 18、hpad 16、row_h = clamp(sh*0.05, 44, 58)、五个字号。
-- 抄两份的直接后果是改行高只改一处，两个面板的行会差 1~2px，
-- 用户能看出来「这两个页面不是一套」。
local Screen = require("device").screen
local Font = require("ui/font")

local M = {}

--- @param opts.W 面板外宽（关于本机在贴边/居中两种模式取不同值）
--- @param opts.sh 屏高，默认取当前屏幕
--- @return 一份度量表（pad / inner_w / hpad / content_w / row_h / face_*）
function M.new(opts)
    opts = opts or {}
    local sh = opts.sh or Screen:getHeight()
    local W = opts.W or Screen:getWidth()
    local pad = Screen:scaleBySize(18)
    local inner_w = W - pad * 2
    local hpad = Screen:scaleBySize(16)
    return {
        W = W, pad = pad, inner_w = inner_w, hpad = hpad,
        content_w = inner_w - 2 * hpad,
        row_h = math.max(Screen:scaleBySize(44),
            math.min(Screen:scaleBySize(58), math.floor(sh * 0.05))),
        face_title = Font:getFace("cfont", 22),
        face_group = Font:getFace("cfont", 15),
        face_row = Font:getFace("cfont", 17),
        face_value = Font:getFace("cfont", 16),
        face_hint = Font:getFace("smallinfofont", 13),
    }
end

return M
