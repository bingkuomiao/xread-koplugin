-- xread.koplugin/xread/data/json_cache.lua
-- 缓存落盘基类（0.6.210 / P4）。
--
-- 四套缓存（chapter / meta / comic / cover）各自的「存什么」不同：
--   chapter 是分片 TXT，meta 是 JSON，comic 是 CBZ + 清单，cover 是图片；
-- 但「怎么安全落盘、怎么判新旧、怎么按 LRU/TTL 回收」是同一套。
-- 本模块只承接这层文件系统共性，不规定业务格式：
--   atomic_write / read_text / read_json / write_json / mtime / hdr
--   each_dir / dir_bytes / stats / flat_stats / gc_lru / gc_by_age / clear_all / purge
--   limit_bytes / window / plan_evict（0.7.15 起：淘汰「策略」也在这里，见下）
--
-- 0.7.15（缓存融合）：小说与漫画过去各写一套「保护窗口 + LRU + 额度」，
-- 决策逻辑重复在 chapter_cache.trimBook（按 |i-around|<=window 删）、
-- comic_cache.trimBook（窗口内保 + 散落 LRU + 数量 + 总额）、comic_cache.trimGlobal
-- 与 gc_lru（全局 LRU）。四处口径漂移过一次（0.7.9 的 total 只算窗口话，额度失效）。
-- 现在统一成两个纯函数：
--   window(kind, center, opts)  —— 保护窗口形状只在这里定义（对称 / 不对称两种）
--   plan_evict(list, opts)      —— 「谁该删」只在这里决定（protect / keep / limit）
-- 两个缓存只负责「自己的单位怎么落盘、怎么校验、删完补什么附属文件」。
-- 参数差别就是全部差别：小说 keep=0（窗口外全删、不设单书额度）；
-- 漫画 keep=comic_keep_issues、limit=comic_cache_mb；全局回收 keep=nil（只按额度收）。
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

--- MB → 字节；非法/缺省时才用 fallback。
-- 0.7.17：显式 mb<=0 一律返回 0 字节 = 「只留 protect，其余全删」（0.7.15 之前
-- `limit = mb*1MB` 时代就是这个语义：mb=0 → limit=0 → 额度刀删光散落包）。
-- 0.7.15 新写的 plan_evict 把 limit<=0 当 math.huge，于是手改配置成
-- `comic_cache_mb=0` 会从「极限清理」翻转成「永不按额度回收」，与 UI 档位 64/128/256
-- 之外的旧配置语义断路。现在两处口径重新对齐：nil=不按额度收，0=零额度。
function M.limit_bytes(mb, fallback)
    local n = tonumber(mb)
    if not n then n = tonumber(fallback) or 0 end
    if n <= 0 then return 0 end
    return math.floor(n * 1024 * 1024)
end

--- 保护窗口唯一实现（0.7.15）：小说对称、漫画不对称，但形状只在这里写一次。
--   kind="chapter"：当前章 ± window（默认 0，调用方传 chapter_cache_window）
--   kind="issue"  ：当前话 -1 .. +ahead（往前固定 1 话，0.7.12 起与预取边界对齐，
--                  否则窗口外那话会被 comic_keep_issues 留在盘上，目录灰底多亮一格）
-- @return 升序话号数组，已裁掉 < 1 的项；center 非法时返回空数组
function M.window(kind, center, opts)
    opts = opts or {}
    local out = {}
    local c = tonumber(center)
    if not c or c < 1 then return out end
    c = math.floor(c)
    if kind == "chapter" then
        local w = math.max(0, math.floor(tonumber(opts.window) or 0))
        for idx = math.max(1, c - w), c + w do out[#out + 1] = idx end
    else
        local ahead = math.max(0, math.floor(tonumber(opts.ahead) or 0))
        for k = -1, ahead do
            local idx = c + k
            if idx >= 1 then out[#out + 1] = idx end
        end
    end
    return out
end

--- 统一淘汰计划（0.7.15）：纯函数，不碰文件系统，只回答「删哪些、省多少、还超多少」。
-- 语义（与 0.7.8/0.7.9 的漫画口径逐条对齐，小说只是参数退化成「窗口外全删」）：
--   1) protect 命中的项（key 集合）一律不动 —— 正在读的那章/那话、相邻窗口；
--   2) 其余按 LRU 排（mtime 旧优先，同 mtime 时 key 小优先）；
--   3) 第一刀看数量：窗口外最多留 keep 项。keep=0 → 全删；keep=nil → 不按数量收；
--   4) 第二刀看额度：总量仍超 limit 就继续删最旧的散落项（protected 一个不碰）；
--      0.7.17：limit=nil → 不按额度收；limit=0 → 零额度（删光散落包，只留 protect）；
--   5) 受保护项自己就超额度时删无可删，把超出部分作为 over 回报给调用方落日志。
-- @param list { {key=|index=, size=, mtime=} ... }（key 缺省取 index，再缺省取 path）
-- @param opts { protect=set, keep=number|nil, limit=bytes|nil }
-- @return drop 数组, freed 字节, over 字节
function M.plan_evict(list, opts)
    opts = opts or {}
    local protect = opts.protect or {}
    -- 0.7.17：只有「没给额度」才是不限额。给 0 是明确的零额度（见 limit_bytes 注释）。
    local limit = tonumber(opts.limit)
    if not limit then limit = math.huge end
    if limit < 0 then limit = 0 end
    local keep_n
    if opts.keep ~= nil then
        keep_n = math.max(0, math.floor(tonumber(opts.keep) or 0))
    end
    local total, spill = 0, {}
    for _i, it in ipairs(list or {}) do
        total = total + (it.size or 0)
        local k = M.evict_key(it)
        if not protect[k] then spill[#spill + 1] = it end
    end
    table.sort(spill, function(a, b)
        if (a.mtime or 0) ~= (b.mtime or 0) then return (a.mtime or 0) < (b.mtime or 0) end
        local ka, kb = M.evict_key(a), M.evict_key(b)
        if type(ka) == type(kb) then return ka < kb end
        return tostring(ka) < tostring(kb)
    end)
    local drop, freed, start = {}, 0, 1
    local function take(it)
        drop[#drop + 1] = it
        freed = freed + (it.size or 0)
        total = total - (it.size or 0)
    end
    -- 第一刀：数量上限。keep=0 时这里就把窗口外全删了（小说的语义）。
    if keep_n ~= nil then
        local cut = #spill - keep_n
        if cut > 0 then
            for i = 1, cut do take(spill[i]) end
            start = cut + 1
        end
    end
    -- 第二刀：额度。total 计的是「磁盘真实总量」（窗口 + 散落），不是只算窗口话。
    for i = start, #spill do
        if total <= limit then break end
        take(spill[i])
    end
    local over = total > limit and (total - limit) or 0
    return drop, freed, over
end

--- 回收节流决策（0.7.15，纯函数）：小说/漫画共用「多久允许再全扫一次目录」。
-- 每落一话/一章都全扫目录，预取连落三个就在同一帧里叠三次；节流把真扫压到
-- 每 gap 秒一次，期间来的请求由调用方记一笔、这拍过去补跑最后一次。
-- @param state { key=上次对象标识, at=上次真扫时刻, cool_until=看门狗冷却截止 }
-- @param force true = 立刻跑（关书/删书/开书首包，这些是「必须收敛」的时机）
-- @return "run" | "defer"（同对象还在窗口内，记 pending）| "cool"（本机太慢，先别扫）
function M.throttle(state, key, now, force, gap)
    state = state or {}
    if force then return "run" end
    -- 冷却优先于 defer：本机已经扛不住全扫时，不该再排一次「等会儿补跑」，
    -- 那一拍落进冷却期照样会被丢掉，只是白占一个定时器。
    if now < (tonumber(state.cool_until) or 0) then return "cool" end
    local at, gap_s = tonumber(state.at) or 0, tonumber(gap) or 0
    if key ~= nil and state.key == key and (now - at) < gap_s then return "defer" end
    return "run"
end

--- 淘汰项的身份：key > index > path（漫画按话号、全局按路径、章节按章号）。
function M.evict_key(it)
    if it.key ~= nil then return it.key end
    if it.index ~= nil then return it.index end
    return it.path
end

--- 按额度回收：从「最久没读」的一级目录整本删除，直到总量 ≤ limit_mb。
--- dir_bytes(dir) 由业务提供（chapter 只算 xx.txt，cover 可算全部文件）。
function M.gc_lru(root, limit_mb, keep_dir, dir_bytes)
    local limit = M.limit_bytes(limit_mb, 32)
    if limit <= 0 then return 0 end
    keep_dir = keep_dir and tostring(keep_dir) or nil
    local list, total = {}, 0
    M.each_dir(root, function(dir)
        local size = dir_bytes and dir_bytes(dir) or M.dir_bytes(dir)
        local used = M.mtime(dir .. "/.used") or M.mtime(dir) or 0
        list[#list + 1] = { key = dir, size = size, mtime = used }
        total = total + size
    end)
    if total <= limit then return 0 end
    -- keep=nil：整本回收只受额度约束（不按「留几个散落」收）。
    local protect = keep_dir and { [keep_dir] = true } or nil
    local drop, freed = M.plan_evict(list, { protect = protect, limit = limit })
    for _i, it in ipairs(drop) do M.purge(it.key) end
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
