-- xread/core/metrics.lua
-- 0.8.4：纯数值叶子下沉到 core 层（不 require 任何 device/ui/xread 模块），
-- 避免 xreadui 反向依赖 ui 层，同时继续作为 clamp 的唯一实现。
local M = {}
--- 数值夹取：nil/字符串先归一，纯数字行为与旧实现一致。
function M.clamp(v, a, b)
    v = tonumber(v)
    if v == nil then v = a end
    if a ~= nil and v < a then v = a end
    if b ~= nil and v > b then v = b end
    return v
end
return M