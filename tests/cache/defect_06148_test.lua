package.path = "./common/?.lua;./frontend/?.lua;./?.lua;./plugins/xread.koplugin/?.lua;" .. package.path
package.preload["libs/libkoreader-lfs"] = function()
  local f = assert(package.loadlib("./libs/libkoreader-lfs.so", "luaopen_lfs"))
  return f()
end
require("ffi/loadlib")

-- ---------- D9：目录缓存原子写 ----------
local MC = require("xread.meta_cache")
os.execute("rm -rf /tmp/m9test")
local mc = MC:new("/tmp/m9test/meta")
local book = { name = "测试书", bookUrl = "http://xread/book/1", totalChapterNum = 5 }
local chs = {}
for i = 1, 5 do chs[i] = { title = "第" .. i .. "章", url = "http://xread/ch/" .. i } end
assert(mc:putChapters(book, chs))
local got = mc:getChapters(book, 1800)
assert(got and #got == 5, "chapters roundtrip")
assert(mc:hasFreshChapters(book, 1800), "hasFresh")
-- 写两次不应留下任何 .tmp 残渣
mc:putChapters(book, chs)
local left = 0
for name in require("libs/libkoreader-lfs").dir("/tmp/m9test/meta") do
  if tostring(name):match("%.tmp$") then left = left + 1 end
end
assert(left == 0, "atomic write leaves no .tmp")
print("1 meta_cache 原子写 OK（无 .tmp 残渣）")

-- ---------- D4/D10：分片 tmp 唯一名 + has 有效性 ----------
local CC = require("xread.chapter_cache")
os.execute("rm -rf /tmp/c4test")
local c = CC:new("/tmp/c4test")
local b2 = { name = "并发书", bookUrl = "http://xread/book/2" }
local U1, U2 = "http://xread/ch/1", "http://xread/ch/1?v=2"
local body = string.rep("正", 120)
-- 同一章连续写两次（模拟主线程兜底 + 子进程），最终应是一份完整正文
assert(c:put(b2, 1, body, U1))
assert(c:put(b2, 1, body .. "新", U1))
assert(c:get(b2, 1, U1) == body .. "新", "last write wins")
local dir = c:dirFor(b2)
local tmps = 0
for name in require("libs/libkoreader-lfs").dir(dir) do
  if tostring(name):match("%.tmp$") then tmps = tmps + 1 end
end
assert(tmps == 0, "no leftover tmp")
print("2 分片并发写 OK（tmp 唯一名、无残渣）")

-- has 与 get 口径统一
assert(c:has(b2, 1, U1) == true, "has hit")
assert(c:has(b2, 1, U2) == false, "has 身份不符应判未命中")
local short = dir .. "/00009.txt"
local f = io.open(short, "w"); f:write("x"); f:close()
assert(c:has(b2, 9, U1) == false, "has 半截文件应判未命中")
assert(c:get(b2, 9, U1) == nil)
print("3 has/get 口径统一 OK")

-- ---------- D3：漫画身份清单 ----------
local Comic = require("xread.comic_cache")
os.execute("rm -rf /tmp/cc3test")
os.execute("mkdir -p /tmp/cc3test")
local lfs = require("libs/libkoreader-lfs")
local pack = "/tmp/cc3test/book_12.cbz"
local fh = io.open(pack, "wb")
-- 造一个最小合法 zip 尾：PK\x05\x06 + 条目数 2
fh:write(string.rep("J", 1200))
fh:write(string.char(80, 75, 5, 6) .. string.rep("\0", 6) .. string.char(2, 0) .. string.rep("\0", 6))
fh:close()
assert(Comic.packOk(pack), "packOk")
assert(Comic.identityOk(pack, "http://xread/book/3", "http://xread/ch/12") == true, "老包无清单放行")
Comic.writeMan(pack, { book = "http://xread/book/3", chapter = "http://xread/ch/12", pages = 18, total = 18, complete = true })
local man = Comic.readMan(pack)
assert(man and man.pages == 18 and man.complete == 1, "man roundtrip")
local ok1, why1 = Comic.identityOk(pack, "http://xread/book/3", "http://xread/ch/12")
assert(ok1 == true and why1 == "ok", "身份一致")
local ok2, why2 = Comic.identityOk(pack, "http://xread/book/3", "http://xread/ch/13")
assert(ok2 == false and why2 == "chapter_mismatch", "章节漂移应判废：" .. tostring(why2))
local ok3, why3 = Comic.identityOk(pack, "http://xread/book/4", "http://xread/ch/12")
assert(ok3 == false and why3 == "book_mismatch", "换书应判废")
print("4 漫画身份清单 OK（章节漂移/换书都判废）")

-- 额度删除要把清单一起清掉
Comic.markDone(pack, 18)
local del = Comic.trimBook("/tmp/cc3test", "book", 99, 1, 1)
assert(del >= 1, "trim 删掉旧话")
assert(not lfs.attributes(pack .. ".man", "mode"), "清单应随包删除")
assert(not lfs.attributes(pack .. ".done", "mode"), ".done 应随包删除")
print("5 额度回收连带清理 OK")
print("ALL PASS")
