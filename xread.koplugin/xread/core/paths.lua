-- xread/core/paths.lua
-- 0.6.251：插件路径单例。BOOK_DIR 由宿主 main.lua 装配时 set 一次，其余模块直接取，不再透传 env。
local M = {}

local book_dir
local diag_dir

function M.set(dir)
    if type(dir) == "string" and dir ~= "" then book_dir = dir end
end

function M.bookDir()
    if not book_dir then
        -- 0.6.253：去掉 require 的裸 pcall 兜底；datastorage 取不到就退化到相对目录。
        local DS = require("datastorage")
        book_dir = (DS and DS:getDataDir() or ".") .. "/xread_books"
    end
    return book_dir
end

--- 0.7.19：诊断文件专项目录 <data>/xread-diag/（日志与诊断包都放这里）。
--- 以前日志塞在 xread_books/ 里、诊断包散在 <data>/ 根下，用户找不到也看不出该删哪些；
--- 单独一个目录后「清理/打包/发给别人」都是一个文件夹的事。
function M.diagDir()
    if not diag_dir then
        local DS = require("datastorage")
        diag_dir = (DS and DS:getDataDir() or ".") .. "/xread-diag"
    end
    return diag_dir
end

function M.debugLogPath() return M.diagDir() .. "/xread_debug.log" end

return M
