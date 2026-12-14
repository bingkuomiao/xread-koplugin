-- xread.koplugin/xread/data/json_cache.lua
-- 缓存落盘基类（0.6.210 / P4）。
--
-- 四套缓存（chapter / meta / comic / cover）各自的「存什么」不同：
--   chapter 是分片 TXT，meta 是 JSON，comic 是 CBZ + 清单，cover 是图片；
-- 但「怎么安全落盘、怎么判新旧、怎么按 LRU/TTL 回收」是同一套。
-- 本模块只承接这层文件系统共性，不规定业务格式：
--   atomic_write / read_text / read_json / write_json / mtime / hdr
--   each_dir / dir_bytes / stats / flat_stats / gc_lru / gc_by_age / clear_all / purge
--
-- 约定：所有函数都不抛异常；失败返回 nil/false/0，由调用方决定降级。
local lfs = require("libs/libkoreader-lfs")
local Err = require("xread.core.err")
local guard = Err.scope("jc", "jc.guard").safe
local function probe(fn, ...) return Err.probe("jc", "jc.probe", fn, ...) end

local M = {}

local _uniq_base, _uniq_seq

function M.uniq_suffix()
    if not _uniq_base then
        _uniq_base = tostring(os.time())
        probe(function()
            local t = os.tmpname()
            probe(os.remove, t)
            local s = tostring(t):gsub("[^%w]", "")
            if #s >= 6 then _uniq_base = s:sub(-6) end
        end)
    end
    _uniq_seq = (_uniq_seq or 0) + 1
    return _uniq_base .. "-" .. tostring(_uniq_seq)
end

--- 先写本进程独占的 .tmp，再 rename 覆盖；rename 失败退化为直接写。
function M.atomic_write(path, payload)
    if not path or type(payload) ~= "string" then return nil end
    local tmp = path .. "." .. M.uniq_suffix() .. ".tmp"
    local f = io.open(tmp, "w")
    if not f then return nil end
    local okw = f:write(payload)
    f:close()
    if not okw then
        probe(os.remove, tmp)
        return nil
    end
    if os.rename(tmp, path) then return path end
    probe(os.remove, tmp)
    local f2 = io.open(path, "w")
    if not f2 then return nil end
    local ok2 = f2:write(payload)
    f2:close()
    return ok2 and path or nil
end

function M.read_text(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

local json = require("xread.core.json")   -- 0.6.259：统一出口

function M.read_json(path)
    local s = M.read_text(path)
    if type(s) ~= "string" or #s < 2 then return nil end
    local ok, data = guard(function() return json.decode(s) end)
    if ok and type(data) == "table" then return data end
    return nil
end

function M.write_json(path, data)
    local ok, s = guard(function() return json.encode(data) end)
    if not ok or type(s) ~= "string" then return nil end
    return M.atomic_write(path, s)
end

function M.mtime(path)
    local a = lfs.attributes(path, "modification")
    return a and tonumber(a) or nil
end

function M.hdr_path(path) return path .. ".hdr" end

function M.read_hdr(path)
    local s = M.read_text(M.hdr_path(path))
    if type(s) ~= "string" then return nil end
    local t, total, n = s:match("^(%-?%d+)\t(%-?%d+)\t(%d+)")
    if not t then return nil end
    return { time = tonumber(t) or 0, total = tonumber(total) or 0, n = tonumber(n) or 0 }
end

function M.write_hdr(path, time, total, n)
    M.atomic_write(M.hdr_path(path),
        string.format("%d\t%d\t%d\n", tonumber(time) or 0, tonumber(total) or 0, tonumber(n) or 0))
    return true
end

--- 遍历 root 下的一级子目录（跳过 "." / ".."）；单层缓存目录的公共入口。
function M.each_dir(root, fn)
    guard(function()
        for name in lfs.dir(root) do
            name = tostring(name)
            if name ~= "." and name ~= ".." then
                local dir = root .. "/" .. name
                if lfs.attributes(dir, "mode") == "directory" then fn(dir) end
            end
        end
    end)
end

--- 目录占用；pattern 为 nil 时统计所有普通文件。
function M.dir_bytes(dir, pattern)
    local bytes = 0
    guard(function()
        for name in lfs.dir(dir) do
            name = tostring(name)
            if not pattern or name:match(pattern) then
                local attr = lfs.attributes(dir .. "/" .. name)
                if attr and attr.mode == "file" and attr.size then bytes = bytes + attr.size end
            end
        end
    end)
    return bytes
end

--- 全目录统计：字节 / 文件数 / 一级目录数。
function M.stats(root, pattern)
    local bytes, files, books = 0, 0, 0
    M.each_dir(root, function(dir)
        books = books + 1
        bytes = bytes + M.dir_bytes(dir, pattern)
        if pattern then
            local n = 0
            probe(function()
                for f in lfs.dir(dir) do
                    if tostring(f):match(pattern) then n = n + 1 end
                end
            end)
            files = files + n
        end
    end)
    return { bytes = bytes, files = files, books = books }
end

--- 单层目录统计：目录里直接放文件（封面 PNG、漫画包），返回 { bytes =, files = }。
-- 与 stats() 的分工：stats 是「root 下每本书一个子目录」的分片缓存（章节分片），
-- flat_stats 统计目录自身的文件。封面、漫画包是扁平布局，以前各自手写一遍遍历。
-- 0.7.5：cover_cache / comic_cache 的 stats 统一走这里。
function M.flat_stats(dir, pattern)
    local bytes, files = 0, 0
    guard(function()
        for name in lfs.dir(dir) do
            name = tostring(name)
            if name ~= "." and name ~= ".." and (not pattern or name:match(pattern)) then
                local attr = lfs.attributes(dir .. "/" .. name)
                if attr and attr.mode == "file" and attr.size then
                    bytes = bytes + attr.size
                    files = files + 1
                end
            end
        end
    end)
    return { bytes = bytes, files = files }
end

local function purge_deep(dir)
    local ok_dir = probe(function()
        for name in lfs.dir(dir) do
            name = tostring(name)
            if name ~= "." and name ~= ".." then
                local p = dir .. "/" .. name
                if lfs.attributes(p, "mode") == "directory" then
                    purge_deep(p)
                else
                    probe(os.remove, p)
                end
            end
        end
    end)
    if not ok_dir then return false end
    local ok_rm = probe(function() return lfs.rmdir(dir) end)
    if not ok_rm then ok_rm = probe(os.remove, dir) end
    return lfs.attributes(dir, "mode") == nil
end

--- 删目录统一入口：先试 ffi/util.purgeDir（快），失败或没删干净再 Lua 递归。
function M.purge(dir)
    if not dir or dir == "" then return false end
    local ok_util = probe(require, "ffi/util")
    if ok_util then
        probe(function() require("ffi/util").purgeDir(dir) end)
        if lfs.attributes(dir, "mode") == nil then return true end
    end
    return purge_deep(dir)
end

--- 按额度回收：从「最久没读」的一级目录整本删除，直到总量 ≤ limit_mb。
--- dir_bytes(dir) 由业务提供（chapter 只算 xx.txt，cover 可算全部文件）。
function M.gc_lru(root, limit_mb, keep_dir, dir_bytes)
    local limit = math.floor((tonumber(limit_mb) or 32) * 1024 * 1024)
    if limit <= 0 then return 0 end
    keep_dir = keep_dir and tostring(keep_dir) or nil
    local entries, total = {}, 0
    M.each_dir(root, function(dir)
        local size = dir_bytes and dir_bytes(dir) or M.dir_bytes(dir)
        local used = M.mtime(dir .. "/.used") or M.mtime(dir) or 0
        entries[#entries + 1] = { dir = dir, size = size, used = used }
        total = total + size
    end)
    if total <= limit then return 0 end
    table.sort(entries, function(a, b) return (a.used or 0) < (b.used or 0) end)
    local freed = 0
    for _i, e in ipairs(entries) do
        if total - freed <= limit then break end
        if not (keep_dir and e.dir == keep_dir) then
            M.purge(e.dir)
            freed = freed + (e.size or 0)
        end
    end
    return freed
    -- 注意：调用方仍需在自己的缓存表上把 keep_dir 以外的条目失效。
end

--- 按最近使用时间回收过期的一级目录（TTL）；max_age_sec <= 0 关闭。
function M.gc_by_age(root, max_age_sec, keep_dir, now, dir_bytes)
    local ttl = tonumber(max_age_sec) or 0
    if ttl <= 0 then return 0, 0 end
    now = tonumber(now) or os.time()
    keep_dir = keep_dir and tostring(keep_dir) or nil
    local freed, books = 0, 0
    M.each_dir(root, function(dir)
        if keep_dir and dir == keep_dir then return end
        local used = M.mtime(dir .. "/.used") or M.mtime(dir) or 0
        if used > 0 and (now - used) > ttl then
            local size = dir_bytes and dir_bytes(dir) or M.dir_bytes(dir)
            M.purge(dir)
            freed = freed + (size or 0)
            books = books + 1
        end
    end)
    return freed, books
end

function M.clear_all(root, dir_bytes)
    local freed = 0
    M.each_dir(root, function(dir)
        freed = freed + (dir_bytes and dir_bytes(dir) or M.dir_bytes(dir))
        M.purge(dir)
    end)
    return freed
end

return M
