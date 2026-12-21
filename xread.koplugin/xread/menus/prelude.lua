-- xread/menus/prelude.lua
-- 0.6.232：menus/* 里重复了同一套 UI 依赖头部（cache/test/settings 各抄一遍，
-- 8 行窗口重复 18 处全落在这里）。这里收敛为一份，菜单文件只做本地别名，
-- 变量名不变，正文零改动。
local M = {}
M.Autotest    = require("xread.core.autotest")
M.UIManager   = require("ui/uimanager")
M.Device      = require("device")
M.Screen      = require("device").screen
M.util        = require("util")
M.logger      = require("logger")
M._           = require("gettext")
M.T           = require("ffi/util").template
M.UICommon    = require("xread.panels.ui_common")
M.Repaint     = require("xread.uikit.repaint")
M.MenuBuilder = require("xread.panels.menu_builder")
return M
