-- xread.koplugin/xread/core/comic_read_index.lua
-- 0.7.10：漫画「每本书最近读到第几话」的本地轻量记录。
-- 目的：trimGlobal 全局回收时按「所有书的最近窗口」保护，避免别的书包被按 mtime 误删、
-- 下次进书要重下。不依赖 shelf（可能被服务端进度覆盖/过期），关书与开书落点各写一次。
--
-- 落盘路径 <BOOK_DIR>/xread_comic_read.json，格式：
--   { [stem] = { index = <1-based 话号>, ts = <Unix 秒> } }
-- stem = XUtil.hash64(bookUrl)，与 comicPathOf / bookCacheStem 同源；不含书名/URL，体积极小。
-- 所有读写走 json_cache（atomic_write + pcall），坏文件按缺失处理，不让开书/关书崩。
local JC = require("xread.data.json_cache")

local M = {}

function M.path(dir)
    return dir .. "/xread_comic_read.json"
end

--- 读整份话号表；缺失/损坏/格式不对一律返回空表（不抛异常）。
function M.read(dir)
    local d = JC.read_json(M.path(dir))
    return type(d) == "table" and d or {}
end

function M.write(dir, data)
    if type(data) ~= "table" then return false end
    return JC.write_json(M.path(dir), data) and true or false
end

--- 记一本书的最近阅读话号（1-based）。index < 1 或 stem 为空时直接拒绝。
function M.set(dir, stem, index)
    stem = tostring(stem or "")
    index = tonumber(index)
    if stem == "" or not index or index < 1 then return false end
    local d = M.read(dir)
    local rec = d[stem]
    if type(rec) ~= "table" then rec = {} end
    if rec.index == index then return true end
    rec.index = index
    rec.ts = os.time()
    d[stem] = rec
    return M.write(dir, d)
end

--- 查一本书的话号；无记录返回 nil。
function M.get(dir, stem)
    local rec = M.read(dir)[tostring(stem or "")]
    if type(rec) ~= "table" then return nil end
    return tonumber(rec.index)
end

--- 返回 { [stem] = index }，供 trimComicCache 构造全局 protect。
function M.indices(dir)
    local out = {}
    for stem, rec in pairs(M.read(dir)) do
        if type(rec) == "table" and tonumber(rec.index) then
            out[stem] = tonumber(rec.index)
        end
    end
    return out
end

return M
