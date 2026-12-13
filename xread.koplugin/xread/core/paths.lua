-- xread/core/paths.lua
-- 0.6.251：插件路径单例。BOOK_DIR 由宿主 main.lua 装配时 set 一次，其余模块直接取，不再透传 env。
local M = {}

local book_dir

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

function M.debugLogPath() return M.bookDir() .. "/xread_debug.log" end

return M
