-- xread.koplugin/xread/menus.lua
-- 0.6.240：菜单层合装入口。七个规格组各自只暴露 setup(env) 挂回 XRead 方法，
-- 装配顺序沿用 0.6.239 前 feature_menus 的串行顺序，不在此层注入新依赖。
local M = {}

local MENUS = {
    "xread.menus.more",
    "xread.menus.update",
    "xread.menus.test",
    "xread.menus.server",
    "xread.menus.account",
    "xread.menus.cache",
    "xread.menus.settings",
}

function M.setup(env)
    for _i, name in ipairs(MENUS) do
        require(name).setup(env)
    end
end

return M
