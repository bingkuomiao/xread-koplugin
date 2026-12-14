-- xread.koplugin/xread/core/swipe_gate.lua
-- 左右滑动的执行闸门（0.6.162 / D34）。
-- 纯函数，不依赖 UI/设置实例，方便单测：
--   mode = "edge"（只认边缘，默认） / "double"（同向 1.2s 内连划两次） / "off"
--   last = 上一次待确认手势 { dir = "east"|"west", at = os.clock() }
-- 返回：
--   "go"      —— 直接执行（边缘模式 / 已完成二次确认）
--   "confirm" —— 记下本次手势并提示再划一次（连划模式第一次）
--   "ignore"  —— 不处理（关闭滑动或方向无关）
local M = {}

M.CONFIRM_WINDOW = 1.5

function M.gate(mode, dir, last, now)
    if mode == "off" then return "ignore" end
    if mode ~= "edge" and mode ~= "double" then mode = "edge" end
    if dir ~= "east" and dir ~= "west" then return "ignore" end
    if mode == "double" then
        if last and last.dir == dir
            and ((tonumber(now) or 0) - (tonumber(last.at) or 0)) <= M.CONFIRM_WINDOW then
            return "go"
        end
        return "confirm"
    end
    return "go"
end

return M
