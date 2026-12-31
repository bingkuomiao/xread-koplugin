local Safe = require("xread.core.err").scope("comiccache")
local JC = require("xread.data.json_cache")
local lfs = require("libs/libkoreader-lfs")
local M = {}
M.MIN_BYTES = 256
function M.chapterFingerprint(chapters)
    local h, n = 5381, 0
    for i, ch in ipairs(type(chapters) == "table" and chapters or {}) do
        n = i
        local s = tostring(ch.url or ch.chapterUrl or ch.title or ch.name or i)
        for j = 1, #s do h = (h * 33 + s:byte(j)) % 4294967296 end
        h = (h * 33 + i) % 4294967296
    end
    return tostring(n) .. ":" .. tostring(h)
end
function M.pathIsComicPack(path)
    return tostring(path or ""):sub(-4):lower() == ".cbz"
end
local function sizeOf(path)
    local attr = lfs.attributes(path)
    if not attr or attr.mode ~= "file" then return nil end
    return attr.size or 0
end
local function read_u16(s, p)
    local a, b = s:byte(p, p + 1)
    if not a or not b then return nil end
    return a + b * 256
end
local function read_u32(s, p)
    local a, b, c, d = s:byte(p, p + 3)
    if not a or not b or not c or not d then return nil end
    return a + b * 256 + c * 65536 + d * 16777216
end
local function eocd_info(data)
    local sig = string.char(80, 75, 5, 6)
    local pos = 1
    while true do
        local found = data:find(sig, pos, true)
        if not found then return nil end
        local clen = read_u16(data, found + 20) or 0
        if found + 22 + clen - 1 == #data then
            return {
                entries = read_u16(data, found + 10) or 0,
                cd_size = read_u32(data, found + 12) or 0,
                cd_offset = read_u32(data, found + 16) or 0,
            }
        end
        pos = found + 1
    end
end
local function eocd_entries(data)
    local info = eocd_info(data)
    return info and info.entries or nil
end
function M.packOk(path)
    local size = sizeOf(path)
    if not size or size < M.MIN_BYTES then return false end
    local f = io.open(path, "rb")
    if not f then return false end
    local tail = math.min(size, 4096)
    f:seek("set", size - tail)
    local data = f:read("*a") or ""
    f:close()
    local entries = eocd_entries(data)
    return entries ~= nil and entries > 0
end
-- 校验包内条目确实带图片数据：os.tmpname 空文件误判/下载失败会生成只有文件名、
-- 0 字节条目的“合法 ZIP”（EOCD 条目数正常，但每页都是空的，阅读器只显示白页）。
function M.packHasData(path)
    local size = sizeOf(path)
    if not size or size < M.MIN_BYTES then return false end
    local f = io.open(path, "rb")
    if not f then return false end
    local tail_len = math.min(size, 65536)
    f:seek("set", size - tail_len)
    local tail_data = f:read("*a") or ""
    local info = eocd_info(tail_data)
    if not info or info.entries <= 0 or info.cd_size <= 0
        or info.cd_size > 4 * 1024 * 1024
        or info.cd_offset + info.cd_size > size then
        f:close()
        return false
    end
    f:seek("set", info.cd_offset)
    local cd = f:read(info.cd_size) or ""
    f:close()
    if #cd < info.cd_size then return false end
    local pos, seen = 1, 0
    while seen < info.entries do
        if cd:sub(pos, pos + 3) ~= "PK\1\2" then return false end
        local csize = read_u32(cd, pos + 20)
        local usize = read_u32(cd, pos + 24)
        local nlen = read_u16(cd, pos + 28)
        local elen = read_u16(cd, pos + 30)
        local clen = read_u16(cd, pos + 32)
        if not csize or not usize or not nlen or not elen or not clen then return false end
        if csize <= 0 or usize <= 0 then return false end
        seen = seen + 1
        pos = pos + 46 + nlen + elen + clen
    end
    return seen > 0
end
function M.zipPages(path)
    local size = sizeOf(path)
    if not size then return 0 end
    local f = io.open(path, "rb")
    if not f then return 0 end
    local tail = math.min(size, 4096)
    f:seek("set", size - tail)
    local data = f:read("*a") or ""
    f:close()
    return eocd_entries(data) or 0
end
function M.markDone(path, images)
    local f = io.open(path .. ".done", "w")
    if not f then return end
    f:write(tostring(tonumber(images) or 0))
    f:close()
end
function M.clearDone(path)
    Safe.probe(os.remove, path .. ".done")
end
function M.hasDone(path)
    return lfs.attributes(path .. ".done", "mode") == "file"
end
function M.manPath(path)
    return tostring(path) .. ".man"
end
function M.writeMan(path, info)
    info = info or {}
    local function clean(s) return (tostring(s or ""):gsub("%s", "")) end
    local payload = string.format(
        "v=1\nbook=%s\nchapter=%s\nindex=%d\npages=%d\ntotal=%d\nchs=%d\ncomplete=%d\npartial_ok=%d\nsrc=%s\nt=%d\n",
        clean(info.book), clean(info.chapter),
        tonumber(info.index) or 0,
        tonumber(info.pages) or 0, tonumber(info.total) or 0,
        tonumber(info.chs) or 0,
        info.complete and 1 or 0, info.partial_ok and 1 or 0, clean(info.src or "pack"), os.time())
    return JC.atomic_write(M.manPath(path), payload)
end
function M.readMan(path)
    local s = JC.read_text(M.manPath(path)) or ""
    local t = {}
    for k, v in s:gmatch("([%w_]+)=([^%s]*)") do t[k] = v end
    if not t.v then return nil end
    t.index = tonumber(t.index) or 0
    t.pages = tonumber(t.pages) or 0
    t.total = tonumber(t.total) or 0
    t.chs = tonumber(t.chs) or 0
    t.complete = tonumber(t.complete) or 0
    t.partial_ok = tonumber(t.partial_ok) or 0
    return t
end
function M.clearMan(path)
    Safe.probe(os.remove, M.manPath(path))
end
function M.identityOk(path, book_url, chapter_url, want_index)
    local man = M.readMan(path)
    if not man then return false, "no_man" end
    if man.pages <= 0 then return false, "no_pages" end
    local function norm(x) return (tostring(x or ""):gsub("%s", "")) end
    local want_book = norm(book_url)
    if want_book ~= "" and (not man.book or man.book == "" or man.book ~= want_book) then
        return false, "book_mismatch"
    end
    local want_ch = norm(chapter_url)
    if want_ch ~= "" and (not man.chapter or man.chapter == "" or man.chapter ~= want_ch) then
        return false, "chapter_mismatch"
    end
    if want_index ~= nil and tonumber(man.index) ~= tonumber(want_index) then return false, "index_mismatch" end
    return true, "ok"
end
function M.issueFiles(dir, stem)
    local list = {}
    local prefix = tostring(stem) .. "_"
    local plen = #prefix
    local ok, iter, obj = Safe.probe(lfs.dir, dir)
    if not ok then return list end
    for name in iter, obj do
        name = tostring(name)
        if name:sub(1, plen) == prefix and name:sub(-4) == ".cbz" then
            local mid = name:sub(plen + 1, -5)
            if mid ~= "" and mid:match("^%d+$") then
                local path = dir .. "/" .. name
                list[#list + 1] = {
                    index = tonumber(mid),
                    path = path,
                    size = sizeOf(path) or 0,
                    mtime = lfs.attributes(path, "modification") or 0,
                }
            end
        end
    end
    return list
end
function M.recentIndexByStem(dir)
    local best = {}
    local ok, iter, obj = Safe.probe(lfs.dir, dir)
    if not ok then return best end
    for name in iter, obj do
        local stem, idx = tostring(name):match("^(.+)_(%d+)%.cbz$")
        local n = tonumber(idx)
        if stem and n then
            local mt = lfs.attributes(dir .. "/" .. name, "modification") or 0
            if not best[stem] or mt > best[stem].mtime then
                best[stem] = { index = n, mtime = mt }
            end
        end
    end
    return best
end
local PART_MIN_AGE = 300
local function activeParts(shared)
    local active = {}
    if type(shared) ~= "table" or type(shared.tasks) ~= "table" then return active end
    if type(shared.tasks.get) ~= "function" then return active end
    local ok, job = Safe.probe(shared.tasks.get, shared.tasks, "_comic_job")
    if ok and type(job) == "table" and job.part then active[tostring(job.part)] = true end
    local okf, fork = Safe.probe(shared.tasks.get, shared.tasks, "_comic_open_fork")
    if okf and type(fork) == "table" then
        if fork.path then active[tostring(fork.path) .. ".part"] = true end
        if fork.part then active[tostring(fork.part)] = true end
    end
    return active
end
function M.cleanParts(dir, stem, shared, min_age)
    local n = 0
    local prefix = tostring(stem) .. "_"
    local plen = #prefix
    local ok, iter, obj = Safe.probe(lfs.dir, dir)
    if not ok then return 0 end
    local active = activeParts(shared)
    local age_limit = tonumber(min_age) or PART_MIN_AGE
    local now = os.time()
    for name in iter, obj do
        name = tostring(name)
        if name:sub(1, plen) == prefix and name:match("%.cbz%.part") then
            local path = dir .. "/" .. name
            local mt = lfs.attributes(path, "modification") or now
            if not active[path] and (now - mt >= age_limit) then
                Safe.probe(os.remove, path)
                n = n + 1
            end
        end
    end
    return n
end
M.trimGate = JC.throttle
function M.readingWindow(reading, ahead)
    return JC.window("issue", reading, { ahead = ahead })
end
function M.removePack(path)
    local ok, removed = Safe.probe(os.remove, path)
    if not ok then return false end
    if not removed then
        if lfs.attributes(path, "mode") then return false end
    end
    M.clearDone(path)
    M.clearMan(path)
    return ok and removed and true or false
end
function M.trimBook(dir, stem, around, keep, mb, extra_protect)
    local list = M.issueFiles(dir, stem)
    if #list == 0 then return 0, 0, 0 end
    local protect = {}
    if around ~= nil then
        local n = tonumber(around)
        if n then protect[n] = true end
    end
    for _i, idx in ipairs(extra_protect or {}) do
        local n = tonumber(idx)
        if n then protect[n] = true end
    end
    local drop, freed, over = JC.plan_evict(list, {
        protect = protect, keep = keep, limit = JC.limit_bytes(mb, 64) })
    local n_rm = 0
    for _i, it in ipairs(drop) do
        if M.removePack(it.path) then n_rm = n_rm + 1 end
    end
    return n_rm, freed, over
end
-- trimGlobal 优先保留全部 protect；仍超额度时只保 keep_protect（当前书窗口），其余受保护项按 LRU 淘汰。
function M.trimGlobal(dir, mb, protect, keep_protect)
    local function pin_set(t)
        local s = {}
        if type(t) == "table" then
            for _i, p in ipairs(t) do if p then s[p] = true end end
        elseif t then s[t] = true end
        return s
    end
    local keep_pin = keep_protect or (type(protect) == "table" and protect.keep) or nil
    keep_pin = keep_pin and pin_set(keep_pin) or nil
    local pinned = pin_set(protect)
    local list = {}
    local ok, iter, obj = Safe.probe(lfs.dir, dir)
    if not ok then return 0, 0, 0 end
    for name in iter, obj do
        name = tostring(name)
        if name:sub(-4) == ".cbz" then
            local path = dir .. "/" .. name
            list[#list + 1] = { key = path, path = path, size = sizeOf(path) or 0,
                mtime = lfs.attributes(path, "modification") or 0 }
        end
    end
    local limit = JC.limit_bytes(mb, 64)
    local drop, freed, over = JC.plan_evict(list, { protect = pinned, limit = limit })
    if (over or 0) > 0 and keep_pin then
        local dropped = {}
        for _i, it in ipairs(drop) do dropped[it.key] = true end
        local rest = {}
        for _i, it in ipairs(list) do if not dropped[it.key] then rest[#rest + 1] = it end end
        local drop2, freed2, over2 = JC.plan_evict(rest, { protect = keep_pin, limit = limit })
        for _i, it in ipairs(drop2) do table.insert(drop, it) end
        freed = (freed or 0) + (freed2 or 0); over = over2
    end
    local n_rm = 0
    for _i, it in ipairs(drop) do
        if M.removePack(it.path) then n_rm = n_rm + 1 end
    end
    return n_rm, freed or 0, over or 0
end
function M.clearAll(dir)
    local freed = 0
    local ok, iter, obj = Safe.probe(lfs.dir, dir)
    if not ok then return 0 end
    for name in iter, obj do
        name = tostring(name)
        if name:sub(-4) == ".cbz" or name:match("%.cbz%.part") or name:match("%.cbz%.done$")
            or name:match("%.cbz%.man$") then
            local path = dir .. "/" .. name
            local size = sizeOf(path) or 0
            if size > 0 then freed = freed + size end
            Safe.probe(os.remove, path)
        end
    end
    return freed
end
function M.stats(dir)
    local bytes, files = 0, 0
    for _i, pat in ipairs({ "%.cbz$", "%.cbz%.part$", "%.cbz%.done$", "%.cbz%.man$" }) do
        local st = JC.flat_stats(dir, pat)
        bytes = bytes + (st.bytes or 0); files = files + (st.files or 0)
    end
    return { bytes = bytes, files = files }
end
return M
