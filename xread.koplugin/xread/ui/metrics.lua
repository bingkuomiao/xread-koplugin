-- xread/ui/metrics.lua
-- 0.6.243：纯数值层。只做数字运算，不 require 任何 device/ui/xread 模块，
-- 因此可以被 ui_kit、layout、ui_scale 同时依赖而不产生环。
-- 拆出来的原因：clamp 的唯一实现在 layout.lua，ui_kit 又要 layout 的 scaled，
-- 两个模块互相惰性 require 形成唯一一对双向依赖；把纯函数下沉到叶子即解环。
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
