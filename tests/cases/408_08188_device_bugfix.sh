#!/bin/bash
# TC-408 0.8.188 真机反馈三问题修复：删除后 hero 简介迟到回写/作者前缀、空目录书打开不置顶与源回退、服务端已不存在书删除幂等。
CASE_ID="408_08188_device_bugfix"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-408 真机反馈三问题修复"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
hero = C.read_text("home/hero_info", plugin)
meta = C.read_text("cache/meta_cache", plugin)
ob = C.read_text("session/open_book", plugin)
cl = C.read_text("net/client", plugin)

# 1) hero：删除书籍后迟到的简介补全不得回写；作者前缀归一化
assert 'local function clean_author(raw)' in hero, "hero_info 缺少作者归一化函数"
assert 'a = a:gsub("^作者%s*：%s*", "")' in hero and 'a = a:gsub("^作者%s*·%s*", "")' in hero, "作者前缀未按中文冒号/间隔号拆分清理"
assert 'local function hero_still_valid(self, hero_key)' in hero, "hero_info 缺少删除/换书守卫"
assert 'hero_still_valid(self, hero_key)' in hero and 'hero_intro_drop stale key=%s' in hero, "简介补全回调未校验书架与当前 hero"
assert 'local author = clean_author(hero_book.author)' in hero, "hero 作者仍直接拼后端原始 author"

# 2) 空目录书：打开即置顶书架，并支持同域备用源与章节 URL 宏展开
assert 'function MetaCache:touchShelfBook(book_or_url)' in meta, "缺少打开即置顶书架的方法"
assert 'table.insert(d.books, 1, table.remove(d.books, hit_pos))' in meta and 'd.order_dirty = true' in meta, "touchShelfBook 未置顶/标记脏序"
assert 'self:notifyOrderDirty()' in meta, "touchShelfBook 未通知书架顺序更新"
assert '"originName"' in meta, "replaceShelfBook 未允许更新 originName"
assert 'self.meta_cache:touchShelfBook(book.bookUrl or book.name)' in ob, "打开书未调用 touchShelfBook"
assert 'local function _fetch_alt_chapter_list(client, book, origin)' in ob, "缺少同域备用源目录回退"
assert 'chapters_alt source=%s n=%d' in ob, "备用源命中缺少诊断日志"
assert 'cache:replaceShelfBook(book.bookUrl or book.name' in ob, "备用源命中后未写回本地书架 origin"
assert 'api._adoptAltSource = function(self, book, scope)' in ob and 'source_adopt origin=%s name=%s' in ob, "父进程未采纳备用源"
assert 'c:setBookSource(url, url, cur)' in ob, "备用源未异步同步服务端"
assert 'api._adoptAltSource(self, book, scope)' in ob, "目录回调未调用父进程源采纳"

assert 'bookSourceUrl = book.origin }' in cl and 'refresh = refresh, url = book.bookUrl, bookSourceUrl = book.origin,' in cl, "getChapterList 未携带 bookSourceUrl"
assert 'local function expand_chapter_vars(list, book)' in cl and 'return expand_chapter_vars(res.data or {}, book)' in cl, "章节 URL 的 @get 宏未展开"

# 3) 服务端已不存在书：删除/进度接口按幂等成功处理，不恢复本地书架
assert 'local function is_absent_shelf_msg(msg)' in cl, "缺少书架缺失错误分类"
assert 'msg:find("书架书籍不存在", 1, true)' in cl and 'msg:find("书籍未加入书架", 1, true)' in cl, "缺失错误分类未覆盖服务端文案"
assert 'xread deleteBook idempotent absent' in cl, "deleteBook 未将书架不存在视为幂等成功"
assert 'is_absent_shelf_msg(msg) or is_absent_shelf_msg(raw)' in cl, "HTTP 非 200 缺失错误未分类"
assert 'return { isSuccess = true, accepted = false, deleted = true }' in cl, "saveBookProgress 未将已删书进度幂等吸收"

for name, key in (("hero_info", "home/hero_info"), ("meta_cache", "cache/meta_cache"), ("open_book", "session/open_book"), ("client", "net/client")):
    lj = "/opt/koreader/lib/koreader/luajit"
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(key, plugin)], capture_output=True, text=True)
    assert p.returncode == 0, f"语法错误 {name}: {p.stderr}"
print("device_bugfix_static=PASS")
PY
[ "$?" -eq 0 ] || fail "真机三问题静态契约未通过"

PLUGIN_SRC="$PLUGIN_SRC" /opt/koreader/lib/koreader/luajit - <<'LUA'
local plugin = assert(os.getenv("PLUGIN_SRC"))
package.path = plugin .. "/?.lua;" .. plugin .. "/?/init.lua;/opt/koreader/lib/koreader/?.lua;/opt/koreader/lib/koreader/?/init.lua;/opt/koreader/lib/koreader/common/?.lua;" .. package.path
package.loaded["logger"] = { warn = function() end, info = function() end, err = function() end, dbg = function() end }
package.loaded["gettext"] = function(s) return s end
package.loaded["util"] = { makePath = function(d) os.execute("mkdir -p '" .. tostring(d) .. "'") end }
package.loaded["ui/uimanager"] = { nextTick = function() end, scheduleIn = function() end }
package.loaded["libs/libkoreader-lfs"] = { attributes = function(p)
    local f = io.open(p, "r"); if not f then return nil end
    local s = f:read("*a"); f:close()
    return { size = #s, modification = os.time(), ino = 1, change = 0 }
end }
local dir = "/tmp/xread_tc408_" .. tostring({}):match("0x%x+")
os.execute("rm -rf " .. dir)
local MC = require("xread.cache.meta_cache")
local c = MC:new(dir)
assert(c:putShelf({ { bookUrl = "u1", name = "甲" }, { bookUrl = "u2", name = "乙" }, { bookUrl = "u3", name = "丙" } }))
local notified = 0
c.on_order_dirty = function() notified = notified + 1 end
assert(c:touchShelfBook("u2"), "touchShelfBook 返回失败")
local s = c:getShelf(nil)
assert(s[1] and s[1].bookUrl == "u2" and s[2].bookUrl == "u1" and notified >= 1, "打开书未置顶或未通知脏序")
assert(c:touchShelfBook({ bookUrl = "u3" }) and c:getShelf(nil)[1].bookUrl == "u3", "touchShelfBook 传表参数未置顶")
assert(c:touchShelfBook("missing") == nil, "不存在的书应返回 nil")
assert(c:replaceShelfBook("u2", { origin = "https://cxb-pro.cread.com/", originName = "中文书城[api]" }), "replaceShelfBook 失败")
local e
for _, b in ipairs(c:getShelf(nil)) do if b.bookUrl == "u2" then e = b end end
assert(e and e.origin == "https://cxb-pro.cread.com/" and e.originName == "中文书城[api]", "备用源 origin/originName 未写回")
os.execute("rm -rf '" .. dir .. "'")
print("device_bugfix_touch_shelf=PASS")
LUA
[ "$?" -eq 0 ] || fail "touchShelfBook 运行态用例未通过"

echo "PASS: TC-408 device bugfix"
