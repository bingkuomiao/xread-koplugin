-- xread.koplugin/xread/core/frontlight.lua
-- 屏幕亮度（前光）能力探测与读写统一入口（0.7.28）。
-- Kindle 前光机型由 KOReader Device/PowerD 提供接口：Device:hasFrontlight()、
-- powerd.fl_min/fl_max、powerd:frontlightIntensity()、powerd:setIntensity()。
-- 无前光设备（如 Kindle 4/5）返回 nil，调用方据此隐藏亮度区域。
local Safe = require("xread.core.err").scope("frontlight")
local Device = require("device")

local M = {}

--- 返回当前前光状态表 { powerd=, min=, max=, value= }，不支持或异常返回 nil。
function M.state()
    local ok, res = Safe.safe(function()
        if not Device or type(Device.hasFrontlight) ~= "function" then return nil end
        if not Device:hasFrontlight() then return nil end
        local powerd = type(Device.getPowerDevice) == "function" and Device:getPowerDevice() or nil
        if not powerd then return nil end
        local min_v, max_v = tonumber(powerd.fl_min), tonumber(powerd.fl_max)
        if not min_v or not max_v or max_v <= min_v then return nil end
        if type(powerd.frontlightIntensity) ~= "function"
            or type(powerd.setIntensity) ~= "function" then
            return nil
        end
        local value = tonumber(powerd:frontlightIntensity()) or min_v
        if value < min_v then value = min_v elseif value > max_v then value = max_v end
        return { powerd = powerd, min = min_v, max = max_v, value = value }
    end)
    return ok and res or nil
end

--- 设置亮度；返回实际生效值（失败返回 false）。目标值会夹到 [min, max]。
function M.set(state, target)
    if type(state) ~= "table" or not state.powerd then return false end
    local min_v = tonumber(state.min) or 0
    local max_v = tonumber(state.max) or 100
    if max_v <= min_v then return false end
    local value = math.floor((tonumber(target) or min_v) + 0.5)
    if value < min_v then value = min_v elseif value > max_v then value = max_v end
    local ok, actual = Safe.safe(function()
        state.powerd:setIntensity(value)
        if type(state.powerd.updateResumeFrontlightState) == "function" then
            state.powerd:updateResumeFrontlightState()
        end
        return tonumber(state.powerd:frontlightIntensity()) or value
    end)
    if not ok then return false end
    actual = tonumber(actual) or value
    if actual < min_v then actual = min_v elseif actual > max_v then actual = max_v end
    state.value = actual
    return actual
end

return M