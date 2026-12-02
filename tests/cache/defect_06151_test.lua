package.path = "./common/?.lua;./frontend/?.lua;./?.lua;./plugins/xread.koplugin/?.lua;" .. package.path
package.preload["libs/libkoreader-lfs"] = function()
  local f = assert(package.loadlib("./libs/libkoreader-lfs.so", "luaopen_lfs"))
  return f()
end
require("ffi/loadlib")
local lfs = require("libs/libkoreader-lfs")
local XUtil = require("xread.util")
local CC = require("xread.chapter_cache")

-- ---------- D19：64 位指纹 + 改名不换目录 ----------
local h8 = XUtil.hash("http://xread/book/19")
local h16 = XUtil.hash64("http://xread/book/19")
assert(#h8 == 8, "hash 仍是 8 位十六进制")
assert(#h16 == 16 and h16:match("^%x+$"), "hash64 应为 16 位十六进制，实际 " .. tostring(h16))
assert(XUtil.hash64("a") ~= XUtil.hash64("b"), "不同输入应不同指纹")
-- 两路散列不能退化成同一路：否则 16 位只是重复拼同一段
assert(XUtil.hash64("abc"):sub(1, 8) ~= XUtil.hash64("abc"):sub(9), "两段应独立")
print("1 hash64 OK（16 位，两段独立）")

os.execute("rm -rf /tmp/c151test")
local c = CC:new("/tmp/c151test")
local b1 = { name = "旧书名", bookUrl = "http://xread/book/19" }
local b2 = { name = "新书名", bookUrl = "http://xread/book/19" }
local d1 = c:dirFor(b1)
assert(d1:find(XUtil.hash64("http://xread/book/19"), 1, true), "目录名应用 64 位指纹")
assert(c:dirFor(b2) == d1, "同一 bookUrl 改名后目录必须不变（D19 第二半）")
print("2 改名不换目录 OK")

-- ---------- D19：旧 32 位目录懒迁移，缓存不丢 ----------
os.execute("rm -rf /tmp/c151legacy && mkdir -p /tmp/c151legacy")
local c2 = CC:new("/tmp/c151legacy")
local safe = XUtil.safeFileName("迁移书")
local legacy = "/tmp/c151legacy/" .. safe .. "-" .. XUtil.hash("http://xread/book/legacy")
lfs.mkdir(legacy)
local f = io.open(legacy .. "/00001.txt", "w")
f:write("--xread:ch=deadbeef\n" .. string.rep("正", 200)); f:close()
local b3 = { name = "迁移书", bookUrl = "http://xread/book/legacy" }
local nd = c2:dirFor(b3)
assert(nd ~= legacy, "新目录名应不同")
assert(lfs.attributes(nd .. "/00001.txt", "mode") == "file", "旧分片应随目录一起迁过来")
assert(lfs.attributes(legacy, "mode") == nil, "旧目录应已 rename 走")
print("3 旧目录迁移 OK（分片不丢）")

-- ---------- D17：删非空目录（ffi/util 缺失时的兜底） ----------
local c3 = CC:new("/tmp/c151legacy")
local b4 = { name = "删书", bookUrl = "http://xread/book/rm" }
c3:put(b4, 1, string.rep("文", 300), "http://xread/rm/1")
c3:put(b4, 2, string.rep("文", 300), "http://xread/rm/2")
local dir4 = c3:dirFor(b4)
assert(lfs.attributes(dir4 .. "/00001.txt", "mode") == "file", "先确认有分片")
-- 模拟 ffi/util 不可用：把 preload 改成抛错，load 清空
package.loaded["ffi/util"] = nil
package.preload["ffi/util"] = function() error("no ffi/util in this env") end
c3:remove(b4)
assert(lfs.attributes(dir4, "mode") == nil, "非空目录应被递归删掉（D17），实际仍在")
print("4 非空目录删除 OK（不依赖 ffi/util）")

-- ---------- D14：has 不再 io.open 兜底 ----------
-- 语义断言：不存在的分片一定 false；半截分片也 false；正常分片 true。
local b5 = { name = "判定书", bookUrl = "http://xread/book/has" }
assert(c3:has(b5, 1) == false, "缺文件应 false")
lfs.mkdir(c3:dirFor(b5))
local short = c3:dirFor(b5) .. "/00002.txt"
local sf = io.open(short, "w"); sf:write("x"); sf:close()
assert(c3:has(b5, 2) == false, "半截分片应 false")
assert(c3:put(b5, 3, string.rep("正", 200), "http://xread/has/3"))
assert(c3:has(b5, 3) == true, "正常分片应 true")
assert(c3:has(b5, 3, "http://xread/has/3") == true, "身份一致应 true")
assert(c3:has(b5, 3, "http://xread/has/OTHER") == false, "身份不符应 false")
print("5 has 判定口径 OK（D14 去掉 open 兜底后行为不变）")

print("ALL PASS")
