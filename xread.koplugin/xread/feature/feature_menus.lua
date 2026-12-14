-- xread.koplugin/xread/feature/feature_menus.lua
-- 「更多」面板 / 首页管理 / 升级管理 / 关于本机 / 热更新 / 地址与账号管理 / 首页设置。
-- 0.6.218 Batch 2: 按规格组拆分到 xread/menus/*；0.6.240: 子组装配收进合装层 xread/menus。
local M = {}

function M.setup(env)
    require("xread.menus").setup(env)
end

return M
