package.path = "./common/?.lua;./frontend/?.lua;./?.lua;./plugins/xread.koplugin/?.lua;" .. package.path
package.preload["libs/libkoreader-lfs"] = function()
  return assert(package.loadlib("./libs/libkoreader-lfs.so","luaopen_lfs"))()
end
require("ffi/loadlib")
local CC = require("xread.chapter_cache")
os.execute("rm -rf /tmp/gct")
local c = CC:new("/tmp/gct")
local A = {name="旧书", bookUrl="a"}
local B = {name="新书", bookUrl="b"}
for i=1,4 do c:put(A,i,string.rep("甲",400),"http://a/"..i) end
os.execute("sleep 1")
for i=1,4 do c:put(B,i,string.rep("乙",400),"http://b/"..i) end
c:touch(A); os.execute("sleep 1"); c:touch(B)
local st = c:stats()
print(string.format("before: %d books %.1f KB", st.books, st.bytes/1024))
local freed = c:gc(0.007)
st = c:stats()
print(string.format("gc freed %.1f KB → 剩 %d books %.1f KB", freed/1024, st.books, st.bytes/1024))
print("A 还在吗:", c:get(A,1,"http://a/1") ~= nil, "| B 还在吗:", c:get(B,1,"http://b/1") ~= nil)
