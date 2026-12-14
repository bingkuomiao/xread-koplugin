-- xread/quick/local_index.lua —— 扫描本机导出目录，列出可本地阅读的 EPUB。
-- 0.6.283：原散在 feature_quick_actions 中部，供 local_books 与面板共用。

local BookExport = require("xread.book.book_export")
local Err = require("xread.core.err")
local lfs = require("libs/libkoreader-lfs")
local Common = require("xread.quick.common")
local guard = Common.guard

local M = {}

local function listExportedBooks()
        local dir
        local ok = Err.safe("misc", "quick.export.dir", nil, function() dir = BookExport:exportDir() end)
        if not ok or not dir or dir == "" then return "", {} end
        local files = {}
        local ok_lfs, lfs = Err.safe("misc", "quick.lfs.load", nil, require, "libs/libkoreader-lfs")
        if ok_lfs and lfs and lfs.dir then
            local ok_dir, iter, dobj = Err.safe("misc", "quick.lfs.dir", nil, lfs.dir, dir)
            if ok_dir and iter then
                for name in iter, dobj do
                    if type(name) == "string" and name:lower():match("%.epub$") then
                        local path = dir .. "/" .. name
                        local size, mtime = 0, 0
                        guard(function()
                            local attr = lfs.attributes(path)
                            if attr then
                                size = tonumber(attr.size) or 0
                                mtime = tonumber(attr.modification) or 0
                            end
                        end)
                        files[#files + 1] = { name = name, path = path, size = size, mtime = mtime }
                    end
                end
            end
        end
        table.sort(files, function(a, b)
            if (a.mtime or 0) ~= (b.mtime or 0) then return (a.mtime or 0) > (b.mtime or 0) end
            return a.name < b.name
        end)
        return dir, files
    end

-- 0.6.264 装配块：原 M.setup 137..432（296 行）

M.listExportedBooks = listExportedBooks

return M
