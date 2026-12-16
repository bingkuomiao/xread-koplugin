-- xread.koplugin/xread/menus/more.lua

local util = require("util")
local logger = require("logger")
local _ = require("gettext")

local M = {}

function M.setup(env)
    local XRead = env.XRead

    function XRead:showMorePanel()
        -- 「翻页管理」从这里移除了：它并进首页齿轮「设置」的翻页管理分组。
        -- 同一功能保留两个入口，用户会在两份列表里各点一遍。
        -- 「地址管理」「账号管理」从这里移除了：两者在首页齿轮「设置」里都有入口，
        -- 同一功能两处入口，用户会在两份列表里各点一遍。
        -- 「系统管理」= KOReader 自身菜单入口；「插件管理」= 本机开机默认界面与亮度调节。
        self:showMoreListPanel(_("更多设置"), {
            -- 0.6.224：我的书架 / 本地书架 从这里移除，统一收口到 KOReader 主菜单
            -- 「阅读X → 我的书架 / 本地书架」，避免同一入口在「更多」里重复。
            -- 0.7.30：图标互换——「系统管理」用缩小型 KOReader 图标 ko-reader，「插件管理」沿用 puzzle。
            { label = _("系统管理"), icon = "ko-reader", chevron = true,
              callback = function() self:openReaderMenuFromHome() end },
            { label = _("插件管理"), icon = "puzzle", chevron = true,
              callback = function() self:showBootManage() end },
            -- 「升级管理」已从更多页移除：检查更新统一走「关于本机」，
            -- 升级只会在启动时静默查一次，之后都靠这里的「检查更新」手动触发。
            -- 0.6.145：缓存管理放在「关于本机」上面（用户要求，它属于本机维护类）。
            { label = _("缓存管理"), icon = "cache", chevron = true,
              callback = function() self:showCacheManage() end },
            -- 0.6.222：测试管理从 KOReader 主菜单移到「更多」，紧贴「关于本机」之上。
            { label = _("测试管理"), icon = "diagnostics", chevron = true,
              callback = function() self:showTestManage() end },
            { label = _("关于本机"), icon = "info", chevron = true,
              callback = function() self:showAboutPanel(true) end },
        }, { half_screen = true })
    end

end

return M
