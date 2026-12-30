#!/bin/bash
# TC-368 0.8.150 漫画空图片误判成功与坏缓存校验
# 根因：pack.launch_job 用 os.tmpname()（Linux 会先创建 0 字节文件）作为下载输出；
#       子进程下载失败只写 .err，父进程 read_and_remove 读到空字符串 "" 仍当作成功，
#       于是 9 页 cbz 只有 0 字节条目（~1246B），缓存被标 complete/done 且打开白页。
# 契约：空临时文件必须视为下载失败；缓存命中须校验 ZIP 条目有真实图片数据。
CASE_ID="368_08150_comic_empty_images"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-368 0.8.150 漫画空图片误判成功与坏缓存校验"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C
plugin = Path(os.environ["PLUGIN_SRC"])
def read(key): return C.read_text(key, plugin)

pk = read("feature/cache/pack")
assert 'if type(data) ~= "string" or data == "" then return nil end' in pk, "空下载文件仍被当作图片数据"
assert "if out then guard(os.remove, out) end" in pk, "os.tmpname 预创建的 0 字节文件未先清理"
assert "local function write_download_err(errp, err)" in pk, "下载失败未统一写入错误文件"
assert "type(data) == \"string\" and #data > 0" in pk, "启动下载 job 未校验空数据"
assert 'err = "图片过小"' in pk, "批量下载未复核最小图片大小"

cc = read("cache/comic_cache")
assert "function M.packHasData(path)" in cc, "comic_cache 缺少 ZIP 图片数据校验"
assert 'if csize <= 0 or usize <= 0 then return false end' in cc, "packHasData 未拦截 0 字节条目"
assert "partial_ok=%d" in cc and '([%w_]+)=([^%s]*)' in cc, "man 部分成功标记未写入或 key 解析不支持下划线"
assert "t.partial_ok = tonumber(t.partial_ok) or 0" in cc, "readMan 未读取 partial_ok"

co = read("feature/cache/comic_open")
ident = co[co.index("local function identityGood(path)"):co.index("local function openIt()")]
assert "ComicCache.packHasData(path)" in ident, "identityGood 未拦截空图片坏包"
assert "ComicCache.hasDone" in ident and "tonumber(man.complete) == 1" in ident, "identityGood 半包拒绝契约丢失"
assert "tonumber(man.partial_ok) == 1" in ident, "identityGood 未接受 pages_limit 产生的可读截断包"
ext = co[co.index("function api.extendIfNeeded"):co.index("local function identityGood")]
assert "ComicCache.packHasData(path)" in ext, "extendIfNeeded 仍会等待空图片坏包"

cp = read("feature/cache/comic_open_prefetch")
pg = cp[cp.index("local function packGood(path, book_key, ch, target)"):cp.index("local function detachComicCleanup")]
assert "ComicCache.packHasData(path)" in pg, "预取缓存判断未拦截空图片坏包"
assert 'if not ok_html or type(html) ~= "string" or html == "" then' in cp, "预取未把空正文当作失败"
assert 'if #urls == 0 then' in cp, "预取 0 图片 URL 仍生成空 part"

na = read("net/api")
assert 'if data:sub(1, 64):match("^%s*<") then return nil, "非图片内容" end' in na, "图片 HTML 拦截契约丢失"
assert "local function imageMagicOk(data)" in na and "if not imageMagicOk(data) then" in na, "图片下载未校验文件头魔数"

lj = "/opt/koreader/lib/koreader/luajit"
for key in ("feature/cache/pack", "feature/cache/comic_open", "feature/cache/comic_open_prefetch",
            "cache/comic_cache", "net/api", "main"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(key, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (key, p.stderr)
print("08150_comic_empty_images_static=PASS")
PY
[ "$?" -eq 0 ] || fail "0.8.150 漫画空图片静态契约未通过"

TMPDIR_TEST=$(mktemp -d /tmp/xread_368_XXXX)
python3 - "$TMPDIR_TEST" <<'PY'
import os, sys, zipfile
d = sys.argv[1]
with zipfile.ZipFile(os.path.join(d, "empty.cbz"), "w", zipfile.ZIP_STORED) as z:
    for i in range(1, 10):
        z.writestr("0001_%04d.jpg" % i, b"")
with zipfile.ZipFile(os.path.join(d, "mixed.cbz"), "w", zipfile.ZIP_STORED) as z:
    for i in range(1, 10):
        z.writestr("0001_%04d.jpg" % i, b"" if i == 5 else b"\xff\xd8\xff" + b"x" * 300)
with zipfile.ZipFile(os.path.join(d, "good.cbz"), "w", zipfile.ZIP_STORED) as z:
    for i in range(1, 10):
        z.writestr("0001_%04d.jpg" % i, b"\xff\xd8\xff" + b"x" * 300)
PY

TMPLUA=$(mktemp /tmp/xread_368_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
local K = os.getenv("KOREADER_DIR")
package.path = os.getenv("XREAD_LUA_PATH") .. "/?.lua;" .. K .. "/lib/koreader/common/?.lua;" .. K .. "/lib/koreader/?.lua;" .. package.path
package.cpath = K .. "/lib/koreader/?.so;" .. K .. "/lib/koreader/libs/?.so;" .. package.cpath
package.loaded["xread.core.err"] = { scope = function() return { probe = function(fn, ...) local ok, v = pcall(fn, ...); return ok, v end } end }
package.loaded["xread.data.json_cache"] = {
    atomic_write = function(p, s) local f = assert(io.open(p, "wb")); f:write(s); f:close(); return true end,
    read_text = function(p) local f = io.open(p, "rb"); if not f then return nil end; local s = f:read("*a"); f:close(); return s end,
}
package.loaded["libs/libkoreader-lfs"] = require("libs/libkoreader-lfs")
local CC = require("xread.cache.comic_cache")
local dir = os.getenv("TC368_TMP")
assert(CC.packOk(dir .. "/empty.cbz") == true, "空图片 ZIP 仍是合法 EOCD 包（复现旧误判前提）")
assert(CC.packHasData(dir .. "/empty.cbz") == false, "packHasData 未拦截 9 页全空坏包")
assert(CC.packHasData(dir .. "/mixed.cbz") == false, "packHasData 未拦截夹杂空页的坏包")
assert(CC.packHasData(dir .. "/good.cbz") == true, "packHasData 误拒正常图片包")
CC.writeMan(dir .. "/meta.cbz", { book = "b", chapter = "c", index = 1, pages = 3, total = 12,
    chs = 1, complete = false, partial_ok = true })
local man = CC.readMan(dir .. "/meta.cbz")
assert(man and man.partial_ok == 1, "readMan 无法读取 partial_ok=1（截断可读包会被误判 incomplete）")

package.loaded["xread.core.paths"] = { bookDir = function() return dir end }
package.loaded["xread.core.plog"] = { dlog = function() end, dlogd = function() end, dlogw = function() end }
package.loaded["gettext"] = function(s) return s end
package.loaded["xread.feature.cache.guard"] = function(fn, ...)
    local ok, a, b = pcall(fn, ...)
    if ok then return a, b end
    return false, a
end
package.loaded["xread.cache.comic_cache"] = CC
local Pack = require("xread.feature.cache.pack")
local fake_ffi = {
    runInSubProcess = function() return nil end,
    isSubProcessDone = function() return true end,
    sleep = function() end,
}
local fail_client = { downloadImage = function() return nil, "HTTP 403" end }
local res = Pack.fetchImageBatch(fail_client, { origin = "https://example.test" }, { "https://img.test/a.jpg" }, 1, 1, fake_ffi, { max_parallel = 1 })
assert(#res == 1, "失败下载未返回结果")
assert(res[1].data == nil, "下载失败被误判成成功图片（空文件 bug 回归）")
assert(tostring(res[1].err):find("HTTP 403", 1, true), "下载失败原因丢失: " .. tostring(res[1].err))
local good_client = { downloadImage = function() return "\255\216\255" .. string.rep("x", 200), nil end }
local res2 = Pack.fetchImageBatch(good_client, { origin = "https://example.test" }, { "https://img.test/a.jpg" }, 1, 1, fake_ffi, { max_parallel = 1 })
assert(#res2 == 1 and type(res2[1].data) == "string" and #res2[1].data == 203, "正常图片下载被误判失败")
io.write("TC368 UNIT PASS\n")
LUA

KOREADER_DIR=/opt/koreader XREAD_LUA_PATH="$PLUGIN_SRC" TC368_TMP="$TMPDIR_TEST" \
    /opt/koreader/lib/koreader/luajit "$TMPLUA" >"$RUN_DIR/368_unit.log" 2>&1
rc=$?; cat "$RUN_DIR/368_unit.log" >>"$EMU_LOG" 2>/dev/null || true
rm -rf "$TMPDIR_TEST" "$TMPLUA"
[ $rc -eq 0 ] || fail "TC-368 空图片/坏缓存单测未通过（见 368_unit.log）"
grep -q "TC368 UNIT PASS" "$RUN_DIR/368_unit.log" || fail "TC-368 单测未输出 TC368 UNIT PASS"

case_finish
