-- xread.koplugin/xread/cache/comic_cache.lua 漫画包（<stem>_<话号>.cbz）的完整性判定与额度回收。 
-- 0.6.143（KPW3 500MB 内存口径）解决两件事： 1）残包：.cbz 原来是「直接写最终路径」，中途异常/预算截断会留下半个 zip，
--      而所有调用方只判断「文件 > 1024 字节」——半个包也算完整，打开就是 空白页或者只剩前几张图，且再也不会重下。现在写 .part、成功再 rename，
--      并用「体积下限 + zip 中央目录结束符(EOCD) 且条目数>0」判定有效性。 2）无额度：一话一包，每话几十 MB，翻一本漫画能吃掉几百 MB。现在按
--      「留最近 keep 话 + 总额 mb MB」回收，只删包，不动 _.comic 标记。 
-- 只做文件系统操作，不碰 UI，方便单独跑单测（tests/cache/comic_cache_test.lua）。

local Safe = require("xread.core.err").scope("comiccache")
local JC = require("xread.data.json_cache")
local lfs = require("libs/libkoreader-lfs")

local M = {}

M.MIN_BYTES = 1024

--- 0.6.152（D21）：这个路径是不是漫画包。
--- 后台「缓存更多」在往 SHARED.txt_path 追加章节 HTML，漫画书那个路径就是 .cbz，
--- 追加进去等于把 zip 写废。调用方漏判漫画时，用它做最后一道闸。
function M.pathIsComicPack(path)
    return tostring(path or ""):sub(-4):lower() == ".cbz"
end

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

--- 只读包尾 4KB 的 EOCD，拿条目数（页数）。与 packOk 同口径，不整包解析。
function M.zipPages(path)
    local size = sizeOf(path)
    if not size then return 0 end
    local f = io.open(path, "rb")
    if not f then return 0 end
    local tail = math.min(size, 4096)
    f:seek("set", size - tail)
    local data = f:read("*a") or ""
    f:close()
    local pos = data:find(string.char(80, 75, 5, 6), 1, true)
    if not pos then return 0 end
    local e1, e2 = data:byte(pos + 10), data:byte(pos + 11)
    return (e1 or 0) + (e2 or 0) * 256
end

--- 完整标记：只有「整话都下全了」才写，用来区分「预算截断的可用包」。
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

-- ---------- 0.6.148（D3）：包的身份清单 ---------- 包名是 <stem>_<话号>.cbz，「话号」只是目录里的位置。目录一旦重排/换源/插卷，
-- 同一话号就指向另一话了 —— 而漫画包是跨会话保留的，错图会一直错下去。 这里给每个包配一份 <path>.man，记下「这本书的哪一章、应该有几页、是否下全」：
--   命中前校验书籍/章节指纹，对不上直接丢弃重下（不再错图）； 页数不足（complete=0）当成「能读但缺页」，交给 _comicExtendIfNeeded 后台补。
function M.manPath(path)
    return tostring(path) .. ".man"
end

function M.writeMan(path, info)
    info = info or {}
    local function clean(s) return (tostring(s or ""):gsub("%s", "")) end
    local payload = string.format(
        "v=1\nbook=%s\nchapter=%s\npages=%d\ntotal=%d\ncomplete=%d\nsrc=%s\nt=%d\n",
        clean(info.book), clean(info.chapter),
        tonumber(info.pages) or 0, tonumber(info.total) or 0,
        info.complete and 1 or 0, clean(info.src or "pack"), os.time())
    return JC.atomic_write(M.manPath(path), payload)
end

function M.readMan(path)
    local s = JC.read_text(M.manPath(path)) or ""
    local t = {}
    for k, v in s:gmatch("(%a+)=([^%s]*)") do t[k] = v end
    if not t.v then return nil end
    t.pages = tonumber(t.pages) or 0
    t.total = tonumber(t.total) or 0
    t.complete = tonumber(t.complete) or 0
    return t
end

function M.clearMan(path)
    Safe.probe(os.remove, M.manPath(path))
end

--- 包的身份是否还对得上当前目录里的这一章。
--- 老包没有 .man：按「未知身份」放行（否则老用户所有漫画都要重下一次），
--- 但不能因此当成 Good —— 调用方可以按 hasDone 决定要不要补页。
--- @return ok, why ("ok" / "legacy" / "book_mismatch" / "chapter_mismatch" / "no_pages")
function M.identityOk(path, book_url, chapter_url)
    local man = M.readMan(path)
    if not man then
        -- 0.6.159（D26）：0.6.148 之前的老包没有身份清单，原来一律放行。 目录重排后这些包仍可能错图，而且没有任何「发现不一致」的抓手。
        -- 这里用「包尾 EOCD 条目数 + 当前目录里的话号/URL」补一份弱身份清单 （src=legacy）：下次目录重排、话号对不上时就能被 chapter/ book 校验发现。
        local pages = M.zipPages(path)
        if pages > 0 then
            Safe.safe(function()
                M.writeMan(path, {
                    book = tostring(book_url or ""),
                    chapter = tostring(chapter_url or ""),
                    pages = pages,
                    total = pages,
                    complete = M.hasDone(path) and true or false,
                    src = "legacy",
                })
            end)
            return true, "legacy"
        end
        return true, "legacy"
    end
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

--- 清掉某本书遗留的 .part（写包中断的半成品）
function M.cleanParts(dir, stem)
    local n = 0
    local prefix = tostring(stem) .. "_"
    local plen = #prefix
    local ok, iter, obj = Safe.probe(lfs.dir, dir)
    if not ok then return 0 end
    for name in iter, obj do
        name = tostring(name)
        if name:sub(1, plen) == prefix and name:match("%.cbz%.part") then
            Safe.probe(os.remove, dir .. "/" .. name)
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

--- 本书额度回收：保留「受保护话号 + 最近 keep 话」，再把总量压到 mb 以下。
--- @param around 主保护话号（通常为预取落盘的那话；可能为 nil）
--- @param extra_protect 额外绝不删的话号数组（0.7.7：正在阅读的话，来自 SHARED.index）
-- @return deleted, freed_bytes
function M.trimBook(dir, stem, around, keep, mb, extra_protect)
    keep = math.max(1, tonumber(keep) or 3)
    local limit = math.floor((tonumber(mb) or 64) * 1024 * 1024)
    local list = M.issueFiles(dir, stem)
    if #list == 0 then return 0, 0 end
    table.sort(list, newerFirst)
    local protected, pinned = {}, {}
    if around ~= nil then pinned[tonumber(around)] = true end
    for _i, idx in ipairs(extra_protect or {}) do
        local n = tonumber(idx)
        if n then pinned[n] = true end
    end
    -- 0.7.7：pinned 里的话无论 keep/mb 怎么算都绝不删。0.7.5 实测：预取线程
    -- 落到 i=6 就按 around=6 收一次，把正在 switch 打开的第 9 话包删掉
    -- （freed 字节数与第 9 话完全一致），doc_mismatch→switch 假成功→
    -- 6.5s 超时→退回 showReader 露出底衬文件管理器（用户报的「闪页面」）。
    -- 同时目录缓存态随之乱跳（第 9 话由 cached 变回 nil），即「样式不连贯」。
    for idx in pairs(pinned) do protected[idx] = true end
    -- keep 是「总共留几话」：受保护话号必定在内，其余按最近补足。
    local kept = 0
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
            Safe.probe(os.remove, it.path)
            M.clearDone(it.path)
            M.clearMan(it.path)
            deleted = deleted + 1
            freed = freed + (it.size or 0)
        end
    end
    -- 数量达标后仍可能超额度：从最旧的开始删，但绝不删受保护话（含正在阅读的话）
    table.sort(list, function(a, b) return (a.mtime or 0) < (b.mtime or 0) end)
    local total = 0
    for _i, it in ipairs(list) do
        if protected[it.index] then total = total + (it.size or 0) end
    end
    for _i, it in ipairs(list) do
        if total <= limit then break end
        if protected[it.index] and not pinned[it.index] then
            Safe.probe(os.remove, it.path)
            M.clearDone(it.path)
            M.clearMan(it.path)
            total = total - (it.size or 0)
            deleted = deleted + 1
            freed = freed + (it.size or 0)
        end
    end
    -- 当前话自己就比额度大时删无可删，把超出部分回报给调用方落日志。
    local over = total > limit and (total - limit) or 0
    return deleted, freed, over
end

--- 全局额度回收：所有书的包加起来超过 mb 就从最旧的删（protect 指定绝不删的路径）。
function M.trimGlobal(dir, mb, protect)
    local limit = math.floor((tonumber(mb) or 64) * 1024 * 1024)
    local list, total = {}, 0
    local ok, iter, obj = Safe.probe(lfs.dir, dir)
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
            Safe.probe(os.remove, it.path)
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

--- 总量（给设置页显示用）
function M.stats(dir)
    -- 0.7.5：单层文件遍历统一走 data/json_cache（原来这里手写一遍 lfs.dir）。
    return JC.flat_stats(dir, "%.cbz$")
end

return M
