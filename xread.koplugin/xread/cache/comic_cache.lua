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

--- 0.7.10：从磁盘包名反推「每本书最近缓存的话号」，供全局保护的话号文件兜底。
-- 包名 <stem>_<话号>.cbz；按 mtime 取每 stem 最新一话（没有话号文件时的最差保护，
-- 至少保一话，不整本被 trimGlobal 清空）。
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

--- 本书额度回收（0.7.8）：受保护窗口无条件留，窗口外散落包走 LRU + 容量淘汰。
--- 保护窗口由调用方给出（当前话-1 / 当前话 / 当前话+1..+comic_chapters 配置话数），
--- around（刚落盘的话）也一并保护；窗口内的话无论 keep/mb 怎么算都不删。
--- 窗口外的散落包按 mtime + 话号旧优先淘汰（LRU），直到「散落数 ≤ keep_spill」
--- 且总量 ≤ mb。keep_spill 只管散落包，不再像旧版那样连保护话一起数。
--- 0.7.5 实测教训：预取落 i=6 那次 trim 按 around=6 收，删掉正在 switch 打开的
--- 第 9 话包（闪文件管理器 + 目录灰底 cached→nil）。所以正在阅读的话必须 pin。
--- @param around 主保护话号（通常为预取落盘的那话；可能为 nil）
--- @param keep 窗口外最多留几话散落缓存
--- @param mb 本书容量上限（MB）
--- @param extra_protect 绝不删的话号数组（阅读话及其相邻窗口）
-- @return deleted, freed_bytes, over_bytes
function M.trimBook(dir, stem, around, keep, mb, extra_protect)
    local limit = math.floor((tonumber(mb) or 64) * 1024 * 1024)
    local spill_keep = math.max(0, tonumber(keep) or 0)
    local list = M.issueFiles(dir, stem)
    if #list == 0 then return 0, 0, 0 end
    local protected = {}
    if around ~= nil then
        local n = tonumber(around)
        if n then protected[n] = true end
    end
    for _i, idx in ipairs(extra_protect or {}) do
        local n = tonumber(idx)
        if n then protected[n] = true end
    end
    -- total 计入所有包（窗口 + 散落）：mb 是磁盘真实总量上限，不是「窗口话上限」。
    -- 0.7.9 bugfix：0.7.8 这里只累加 protected，散落包从未计入；第一刀 drop 散落包
    -- 也不减 total，第二刀常因 total 只含窗口话（已 ≤ mb）直接 break —— 实测
    -- 15MB 总量 / mb=12 时 over=0、一个不多删，comic_cache_mb 形同虚设。
    -- 窗口外按 LRU（mtime 旧优先，mtime 相同则话号小优先）排淘汰顺序。
    local total = 0
    local spill = {}
    for _i, it in ipairs(list) do
        total = total + (it.size or 0)
        if not protected[it.index] then spill[#spill + 1] = it end
    end
    table.sort(spill, function(a, b)
        if (a.mtime or 0) ~= (b.mtime or 0) then return (a.mtime or 0) < (b.mtime or 0) end
        return (a.index or 0) < (b.index or 0)
    end)
    local deleted, freed = 0, 0
    local function drop(it)
        Safe.probe(os.remove, it.path)
        M.clearDone(it.path)
        M.clearMan(it.path)
        deleted = deleted + 1
        freed = freed + (it.size or 0)
        total = total - (it.size or 0)
    end
    -- 第一刀：散落包数量超过上限，从最旧开始删（容量没超也收）。
    local excess = #spill - spill_keep
    for i = 1, math.max(0, excess) do drop(spill[i]) end
    -- 第二刀：总量仍超 mb，继续从剩下的最旧散落包删；窗口内一个不碰。
    -- excess<0（散落数不足 keep_spill）时第一刀没删任何包，这里要从 1 起，
    -- 不能从负数下标开始（否则 spill[i] 为 nil，drop 会报错）。
    for i = math.max(1, excess + 1), #spill do
        if total <= limit then break end
        drop(spill[i])
    end
    -- 窗口自身就比额度大时删无可删，把超出部分回报给调用方落日志。
    local over = total > limit and (total - limit) or 0
    return deleted, freed, over
end

--- 全局额度回收：所有书的包加起来超过 mb 就从最旧的删（LRU）。
--- @param protect 绝不删的路径，可为单个路径字符串或路径数组（0.7.8：相邻窗口内多话都要保）
function M.trimGlobal(dir, mb, protect)
    local limit = math.floor((tonumber(mb) or 64) * 1024 * 1024)
    local pinned = {}
    if type(protect) == "table" then
        for _i, p in ipairs(protect) do if p then pinned[p] = true end end
    elseif protect then
        pinned[protect] = true
    end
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
        if not pinned[it.path] then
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
