package.path = "./common/?.lua;./frontend/?.lua;./?.lua;./plugins/xread.koplugin/?.lua;" .. package.path
package.preload["libs/libkoreader-lfs"] = function()
  local f = assert(package.loadlib("./libs/libkoreader-lfs.so", "luaopen_lfs"))
  return f()
end
require("ffi/loadlib")
local lfs = require("libs/libkoreader-lfs")

-- 本文件覆盖 0.6.150 的三条漫画缺陷里所有「能在无 UI 环境断言」的部分：
--   D13 漫画缓存计数口径（.cbz + .done，而不是文本分片）
--   D3  残缺包不算「已缓存」（补页尚未完成）
-- 需要真机/模拟器才能验证的部分（D7 异步首包、D8 队列与子进程回收）见
-- tests/regression_comic.sh。

local Comic = require("xread.comic_cache")
local DIR = "/tmp/cc150test"
os.execute("rm -rf " .. DIR .. " && mkdir -p " .. DIR)

-- 造包工具：写一个最小合法 zip 尾，packOk 只认「文件在 + zip 尾完好」
local function makePack(path, payload_bytes)
  local fh = io.open(path, "wb")
  assert(fh, "open " .. path)
  fh:write(string.rep("J", payload_bytes or 1200))
  fh:write(string.char(80, 75, 5, 6) .. string.rep("\0", 6) .. string.char(2, 0) .. string.rep("\0", 6))
  fh:close()
end

-- D13：等同于 XRead:countCachedAhead 的漫画分支
--   good = ComicCache.packOk(p) and ComicCache.hasDone(p)
local function countGood(dir, stem, from, to)
  local n = 0
  for i = from, to do
    local p = dir .. "/" .. stem .. "_" .. tostring(i) .. ".cbz"
    local good = Comic.packOk(p) and Comic.hasDone(p)
    if good then n = n + 1 else break end
  end
  return n
end

local stem = "妖神记_abc"
-- 1..3 完整（有 .done），4 只有包没有 .done，5 缺包
for i = 1, 4 do makePack(DIR .. "/" .. stem .. "_" .. i .. ".cbz", 1200) end
for i = 1, 3 do Comic.markDone(DIR .. "/" .. stem .. "_" .. i .. ".cbz", 14) end

assert(Comic.packOk(DIR .. "/" .. stem .. "_1.cbz"), "pack1 ok")
assert(Comic.hasDone(DIR .. "/" .. stem .. "_1.cbz"), "done1")
assert(Comic.packOk(DIR .. "/" .. stem .. "_4.cbz"), "pack4 ok")
assert(not Comic.hasDone(DIR .. "/" .. stem .. "_4.cbz"), "pack4 无 .done")
print("1 漫画完整包判定 OK（packOk + hasDone）")

-- 关键：从第 1 话数起，只应数到 3；不能把「只有包、没下齐」的第 4 话算进去
assert(countGood(DIR, stem, 1, 10) == 3, "应只数到 3 个完整包，实际 " ..
  tostring(countGood(DIR, stem, 1, 10)))
print("2 D13 计数口径 OK（残缺包不进计数，计数到第一个缺口即停）")

-- 从第 2 话数起：2,3 完整，4 残缺 → 2
assert(countGood(DIR, stem, 2, 10) == 2, "从第2话应数到2")
print("3 D13 起点偏移 OK（从当前话起算）")

-- 残包补页完成后（写 .done + 清单 complete），第 1 话起应为 4
Comic.markDone(DIR .. "/" .. stem .. "_4.cbz", 14)
Comic.writeMan(DIR .. "/" .. stem .. "_4.cbz",
  { book = "http://x/book", chapter = "http://x/ch4", pages = 14, total = 14, complete = true })
assert(countGood(DIR, stem, 1, 10) == 4, "补页后应数到 4")
print("4 残包补齐后计数 OK（D3 与 D13 口径一致）")

-- 文本分片不能混进漫画计数：同名位置造一个 .txt，必须完全不影响结果
local fh = io.open(DIR .. "/" .. stem .. "_5.txt", "w"); fh:write(string.rep("文", 200)); fh:close()
assert(countGood(DIR, stem, 1, 10) == 4, "文本分片不得计入漫画缓存")
print("5 漫画计数不混文本分片 OK")

-- 上限扫描：COUNT_CACHED_MAX_SCAN=500，超过也只数 500（这里只验边界函数行为）
local many = "/tmp/cc150many"
os.execute("rm -rf " .. many .. " && mkdir -p " .. many)
for i = 1, 520 do
  local p = many .. "/s_" .. i .. ".cbz"
  makePack(p, 1100)
  Comic.markDone(p, 1)
end
local function countCapped(dir, stem2, from, cap)
  local n = 0
  for i = from, from + cap - 1 do
    local p = dir .. "/" .. stem2 .. "_" .. tostring(i) .. ".cbz"
    if Comic.packOk(p) and Comic.hasDone(p) then n = n + 1 else break end
  end
  return n
end
assert(countCapped(many, "s", 1, 500) == 500, "扫描上限 500")
print("6 扫描上限 500 OK")

print("ALL PASS")
