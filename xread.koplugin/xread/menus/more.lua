local util = require("util"); local logger = require("logger"); local _ = require("gettext")
local M = {}
function M.setup(env)
    local XRead = env.XRead; local SHARED = env.SHARED
    local api = SHARED.services.menu_entries or {}; SHARED.services.menu_entries = api
    function api.showMorePanel(self)
        -- 翻页管理、地址管理、账号管理、我的书架/本地书架、升级管理已移除（入口统一收口）。
        -- 「系统管理」= KOReader 自身菜单入口；「插件管理」= 开机界面/书架布局/休眠/亮度；「维护管理」= 设备/屏保/日志。
        -- 0.7.30：图标互换——「系统管理」用缩小型 KOReader 图标 ko-reader，「插件管理」沿用 puzzle。
        SHARED.services.menu_entries.showMoreListPanel(self, _("更多设置"), {
            { label = _("系统管理"), icon = "ko-reader", chevron = true, callback = function() SHARED.services.home.openReaderMenuFromHome(self) end },
            { label = _("插件管理"), icon = "puzzle", chevron = true, callback = function() SHARED.services.boot.showBootManage(self) end },
            { label = _("缓存管理"), icon = "cache", chevron = true, callback = function() SHARED.services.menu_entries.showCacheManage(self) end },
            { label = _("维护管理"), icon = "diagnostics", chevron = true, callback = function() SHARED.services.menu_entries.showTestManage(self) end },
            { label = _("关于本机"), icon = "info", chevron = true, callback = function() SHARED.services.update.showAboutPanel(self, true) end },
        }, { half_screen = true })
    end
end
return M
