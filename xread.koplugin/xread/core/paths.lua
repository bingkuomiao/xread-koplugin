-- xread/core/paths.lua
-- 0.6.251：插件路径单例。运行产物统一到 <data>/xread/（books/diag/update/update/local/wallpaper）；设置文件仍在 <settings>/xread.lua。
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
function M.updateLocalDir() return M.updateDir() .. "/local" end
--- 屏保壁纸目录：<data>/xread/wallpaper/（0.7.75 起）。
function M.wallpaperDir()
    if not wallpaper_dir then wallpaper_dir = M.root() .. "/wallpaper" end
    return wallpaper_dir
end
function M.debugLogPath() return M.diagDir() .. "/xread_debug.log" end
return M
