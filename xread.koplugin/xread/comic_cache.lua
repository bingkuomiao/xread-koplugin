-- xread.koplugin/xread/comic_cache.lua
-- 漫画包（<stem>_<话号>.cbz）的完整性判定与额度回收。
--
-- 0.6.143（KPW3 500MB 内存口径）解决两件事：
--   1）残包：.cbz 原来是「直接写最终路径」，中途异常/预算截断会留下半个 zip，
--      而所有调用方只判断「文件 > 1024 字节」——半个包也算完整，打开就是
--      空白页或者只剩前几张图，且再也不会重下。现在写 .part、成功再 rename，
--      并用「体积下限 + zip 中央目录结束符(EOCD) 且条目数>0」判定有效性。
--   2）无额度：一话一包，每话几十 MB，翻一本漫画能吃掉几百 MB。现在按
--      「留最近 keep 话 + 总额 mb MB」回收，只删包，不动 _.comic 标记。
--
-- 只做文件系统操作，不碰 UI，方便单独跑单测（tests/cache/comic_cache_test.lua）。

local lfs = require("libs/libkoreader-lfs")

local M = {}

M.MIN_BYTES = 1024

local function sizeOf(path)
    local attr = lfs.attributes(path)
    if not attr or attr.mode ~= "file" then return nil end
    return attr.size or 0
end

--- 末尾找 zip 的 EOCD 记录：签名 "PK\x05\x06" + 条目数 > 0。
-- 只读文件尾 4KB，几 MB 的包也不会为了判定把整包读进内存。
function M.packOk(path)
    local size = sizeOf(path)
    if not size or size < M.MIN_BYTES then return false end
    local f = io.open(path, "rb")
    if not f then return false end
    local tail = math.min(size, 4096)
    f:seek("set", size - tail)
    local data = f:read("*a") or ""
    f:close()
    local sig = string.char(80, 75, 5, 6)
    local pos = data:find(sig, 1, true)
    if not pos then return false end
    local e1, e2 = data:byte(pos + 10), data:byte(pos + 11)
    local entries = (e1 or 0) + (e2 or 0) * 256
    return entries > 0
end

--- 完整标记：只有「整话都下全了」才写，用来区分「预算截断的可用包」。
function M.markDone(path, images)
    local f = io.open(path .. ".done", "w")
    if not f then return end
    f:write(tostring(tonumber(images) or 0))
    f:close()
end

function M.clearDone(path)
    pcall(os.remove, path .. ".done")
end

function M.hasDone(path)
    return lfs.attributes(path .. ".done", "mode") == "file"
end

-- ---------- 0.6.148（D3）：包的身份清单 ----------
-- 包名是 <stem>_<话号>.cbz，「话号」只是目录里的位置。目录一旦重排/换源/插卷，
-- 同一话号就指向另一话了 —— 而漫画包是跨会话保留的，错图会一直错下去。
-- 这里给每个包配一份 <path>.man，记下「这本书的哪一章、应该有几页、是否下全」：
--   命中前校验书籍/章节指纹，对不上直接丢弃重下（不再错图）；
--   页数不足（complete=0）当成「能读但缺页」，交给 _comicExtendIfNeeded 后台补。
function M.manPath(path)
    return tostring(path) .. ".man"
end

function M.writeMan(path, info)
    info = info or {}
    local function clean(s) return (tostring(s or ""):gsub("%s", "")) end
    local payload = string.format(
        "v=1\nbook=%s\nchapter=%s\npages=%d\ntotal=%d\ncomplete=%d\nt=%d\n",
        clean(info.book), clean(info.chapter),
        tonumber(info.pages) or 0, tonumber(info.total) or 0,
        info.complete and 1 or 0, os.time())
    local man = M.manPath(path)
    local tmp = man .. "." .. tostring(os.time()) .. ".tmp"
    local f = io.open(tmp, "w")
    if not f then return nil end
    local ok = f:write(payload)
    f:close()
    if not ok then pcall(os.remove, tmp) return nil end
    local okr = os.rename(tmp, man)
    if not okr then
        pcall(os.remove, tmp)
        local f2 = io.open(man, "w")
        if not f2 then return nil end
        f2:write(payload)
        f2:close()
    end
    return man
end

function M.readMan(path)
    local f = io.open(M.manPath(path), "r")
    if not f then return nil end
    local s = f:read("*a") or ""
    f:close()
    local t = {}
    for k, v in s:gmatch("(%a+)=([^%s]*)") do t[k] = v end
    if not t.v then return nil end
    t.pages = tonumber(t.pages) or 0
    t.total = tonumber(t.total) or 0
    t.complete = tonumber(t.complete) or 0
    return t
end

function M.clearMan(path)
    pcall(os.remove, M.manPath(path))
end

--- 包的身份是否还对得上当前目录里的这一章。
--- 老包没有 .man：按「未知身份」放行（否则老用户所有漫画都要重下一次），
--- 但不能因此当成 Good —— 调用方可以按 hasDone 决定要不要补页。
--- @return ok, why ("ok" / "legacy" / "book_mismatch" / "chapter_mismatch" / "no_pages")
function M.identityOk(path, book_url, chapter_url)
    local man = M.readMan(path)
    if not man then return true, "legacy" end
    if man.pages <= 0 then return false, "no_pages" end
    local want_book = tostring(book_url or "")
    if man.book and man.book ~= "" and man.book ~= want_book then
        return false, "book_mismatch"
    end
    local want_ch = tostring(chapter_url or "")
    -- 章节 url 缺失（无正文的聚合节点）时跳过章节校验，只认书籍
    if want_ch ~= "" and man.chapter and man.chapter ~= "" and man.chapter ~= want_ch then
        return false, "chapter_mismatch"
    end
    return true, "ok"
end

--- 收集某本书的所有话包。文件名固定是 <stem>_<话号>.cbz，
--- 用前缀 + 全数字后缀匹配，避免 stem 里的正则元字符（+ . ( )）误伤。
function M.issueFiles(dir, stem)
    local list = {}
    local prefix = tostring(stem) .. "_"
    local plen = #prefix
    local ok, iter, obj = pcall(lfs.dir, dir)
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

--- 清掉某本书遗留的 .part（写包中断的半成品）
function M.cleanParts(dir, stem)
    local n = 0
    local prefix = tostring(stem) .. "_"
    local plen = #prefix
    local ok, iter, obj = pcall(lfs.dir, dir)
    if not ok then return 0 end
    for name in iter, obj do
        name = tostring(name)
        if name:sub(1, plen) == prefix and name:match("%.cbz%.part$") then
            pcall(os.remove, dir .. "/" .. name)
            n = n + 1
        end
    end
    return n
end

--- 按「话号」估算最近使用：话号大的排后面。
-- 不能只看 mtime：预取是先建包后补页，同一本书里 mtime 顺序不保证和话号一致。
local function newerFirst(a, b)
    if (a.mtime or 0) ~= (b.mtime or 0) then return (a.mtime or 0) > (b.mtime or 0) end
    return (a.index or 0) > (b.index or 0)
end

--- 本书额度回收：保留「当前话 + 最近 keep 话」，再把总量压到 mb 以下。
--- @param around 当前话号（可能为 nil，那就只按最近使用保留）
-- @return deleted, freed_bytes
function M.trimBook(dir, stem, around, keep, mb)
    keep = math.max(1, tonumber(keep) or 3)
    local limit = math.floor((tonumber(mb) or 64) * 1024 * 1024)
    local list = M.issueFiles(dir, stem)
    if #list == 0 then return 0, 0 end
    table.sort(list, newerFirst)
    local protected = {}
    -- keep 是「总共留几话」：当前话必定在内，其余按最近补足。
    local kept = 0
    if around then
        protected[tonumber(around)] = true
        kept = 1
    end
    for _i, it in ipairs(list) do
        if protected[it.index] then
            if kept == 0 then kept = 1 end
        elseif kept < keep then
            protected[it.index] = true
            kept = kept + 1
        end
    end
    local deleted, freed = 0, 0
    for _i, it in ipairs(list) do
        if not protected[it.index] then
            pcall(os.remove, it.path)
            M.clearDone(it.path)
            M.clearMan(it.path)
            deleted = deleted + 1
            freed = freed + (it.size or 0)
        end
    end
    -- 数量达标后仍可能超额度：从最旧的开始删，但绝不删当前话
    table.sort(list, function(a, b) return (a.mtime or 0) < (b.mtime or 0) end)
    local total = 0
    for _i, it in ipairs(list) do
        if protected[it.index] then total = total + (it.size or 0) end
    end
    for _i, it in ipairs(list) do
        if total <= limit then break end
        if protected[it.index] and it.index ~= tonumber(around or -1) then
            pcall(os.remove, it.path)
            M.clearDone(it.path)
            M.clearMan(it.path)
            total = total - (it.size or 0)
            deleted = deleted + 1
            freed = freed + (it.size or 0)
        end
    end
    return deleted, freed
end

--- 全局额度回收：所有书的包加起来超过 mb 就从最旧的删（protect 指定绝不删的路径）。
function M.trimGlobal(dir, mb, protect)
    local limit = math.floor((tonumber(mb) or 64) * 1024 * 1024)
    local list, total = {}, 0
    local ok, iter, obj = pcall(lfs.dir, dir)
    if not ok then return 0, 0 end
    for name in iter, obj do
        name = tostring(name)
        if name:sub(-4) == ".cbz" then
            local path = dir .. "/" .. name
            local size = sizeOf(path) or 0
            total = total + size
            list[#list + 1] = { path = path, size = size,
                mtime = lfs.attributes(path, "modification") or 0 }
        end
    end
    if total <= limit then return 0, 0 end
    table.sort(list, function(a, b) return (a.mtime or 0) < (b.mtime or 0) end)
    local deleted, freed = 0, 0
    for _i, it in ipairs(list) do
        if total <= limit then break end
        if it.path ~= protect then
            pcall(os.remove, it.path)
            M.clearDone(it.path)
            M.clearMan(it.path)
            total = total - (it.size or 0)
            deleted = deleted + 1
            freed = freed + (it.size or 0)
        end
    end
    return deleted, freed
end

--- 清空全部漫画包（保留 _.comic 标记：那只是「是不是漫画」的结论，不是缓存内容）
function M.clearAll(dir)
    local freed = 0
    local ok, iter, obj = pcall(lfs.dir, dir)
    if not ok then return 0 end
    for name in iter, obj do
        name = tostring(name)
        if name:sub(-4) == ".cbz" or name:match("%.cbz%.part$") or name:match("%.cbz%.done$")
            or name:match("%.cbz%.man$") then
            local path = dir .. "/" .. name
            local size = sizeOf(path) or 0
            if size > 0 then freed = freed + size end
            pcall(os.remove, path)
        end
    end
    return freed
end

--- 总量（给设置页显示用）
function M.stats(dir)
    local bytes, files = 0, 0
    local ok, iter, obj = pcall(lfs.dir, dir)
    if not ok then return { bytes = 0, files = 0 } end
    for name in iter, obj do
        name = tostring(name)
        if name:sub(-4) == ".cbz" then
            bytes = bytes + (sizeOf(dir .. "/" .. name) or 0)
            files = files + 1
        end
    end
    return { bytes = bytes, files = files }
end

return M
