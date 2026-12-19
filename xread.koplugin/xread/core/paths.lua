-- xread/core/paths.lua
-- 0.6.251：插件路径单例。BOOK_DIR 由宿主 main.lua 装配时 set 一次，其余模块直接取，不再透传 env。
-- 0.7.62：运行产物统一到 <data>/xread/ 一个文件夹下（books / diag / update）。
-- 0.7.75：新增 wallpaper/ 子目录，存放屏保壁纸（由宿主启动时确保存在）。
--   设置文件仍在 <settings>/xread.lua（KOReader 框架固定位置），导出目录仍在文档目录下，
--   两者不搬——只收拢「插件自己读写的数据」。
--   首启把旧三处（<data>/xread_books、<data>/xread-diag、<data>/xread_update）
--   整体 rename 进新位置；目标已存在就不动，绝不覆盖新数据。
local M = {}

local book_dir
local diag_dir
local update_dir
local wallpaper_dir

--- 数据根目录（KOReader 的 DataStorage），取不到就退化到相对目录。
local function dataDir()
    local DS = require("datastorage")
    return (DS and DS:getDataDir() or ".")
end

--- 统一根：<data>/xread
function M.root()
    return dataDir() .. "/xread"
end

function M.set(dir)
    if type(dir) == "string" and dir ~= "" then book_dir = dir end
end

function M.bookDir()
    if not book_dir then book_dir = M.root() .. "/books" end
    return book_dir
end

--- 诊断文件目录：<data>/xread/diag/（日志与诊断包都放这里）。
function M.diagDir()
    if not diag_dir then diag_dir = M.root() .. "/diag" end
    return diag_dir
end

--- 更新包目录：<data>/xread/update/。
function M.updateDir()
    if not update_dir then update_dir = M.root() .. "/update" end
    return update_dir
end

--- 屏保壁纸目录：<data>/xread/wallpaper/（0.7.75 起）。
function M.wallpaperDir()
    if not wallpaper_dir then wallpaper_dir = M.root() .. "/wallpaper" end
    return wallpaper_dir
end

function M.debugLogPath() return M.diagDir() .. "/xread_debug.log" end

return M
