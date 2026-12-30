#!/bin/bash
# TC-360 0.8.142 漫画快速打开成功不再被 _abortOpenAttempt 取消；封面管线 guard 收口
CASE_ID="360_08142_comic_fast_open"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-360 0.8.142 漫画打开与封面管线修复"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C
plugin = Path(os.environ["PLUGIN_SRC"])
def read(key): return C.read_text(key, plugin)

co = read("feature/cache/comic_open")
assert "local function finish_attempt(abort)" in co
seg = co[co.index("local function finish_attempt(abort)"):co.index("local function identityGood")]
assert "abort and type(ob._abortOpenAttempt) == \"function\"" in seg and "ob._finishOpenAttempt" in seg
assert "SHARED.services.open_html.open(self, path, after_open)\n            finish_attempt()" in co, "成功打开后误用 abort 取消代次"
assert co.count("finish_attempt(true)") == 3, "失败分支未走上统一 abort 收口"
assert "id_ok=%s id_why=%s size=%s" in co, "异步失败缺少 pack/identity 诊断日志"

cc = read("cache/comic_cache")
assert "M.MIN_BYTES = 256" in cc, "小图合法漫画包仍被 MIN_BYTES=1024 误拒"
assert 'local function norm(x) return (tostring(x or ""):gsub("%s", "")) end' in cc, "identityOk 未与 writeMan 同样归一去空白"
assert "local want_book = norm(book_url)" in cc and "local want_ch = norm(chapter_url)" in cc

cp = read("cache/cover_pipeline")
assert "guard(os.remove, res_path)" not in cp, "封面管线仍调用未定义全局 guard"
assert "Safe.safe(os.remove, res_path)" in cp, "封面管线 res_path 清理未走 Safe.safe"

na = read("net/api")
assert 'if data:sub(1, 64):match("^%s*<") then return nil, "非图片内容" end' in na, "图片下载未拦截 HTML 错误页"

lj = "/opt/koreader/lib/koreader/luajit"
for key in ("feature/cache/comic_open", "cache/comic_cache", "cache/cover_pipeline", "net/api"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(key, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (key, p.stderr)
print("08142_comic_fast_open_contract=PASS")
PY
[ "$?" -eq 0 ] || fail "0.8.142 漫画快速打开静态契约未通过"

TMPLUA=$(mktemp /tmp/xread_360_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
local K = os.getenv("KOREADER_DIR")
package.path = os.getenv("XREAD_LUA_PATH") .. "/?.lua;" .. K .. "/lib/koreader/common/?.lua;" .. K .. "/lib/koreader/?.lua;" .. package.path
package.cpath = K .. "/lib/koreader/?.so;" .. K .. "/lib/koreader/libs/?.so;" .. package.cpath
package.loaded["xread.core.err"] = { scope = function() return { probe = function(fn, ...) local ok, v = pcall(fn, ...); return ok, v end } end }
package.loaded["xread.data.json_cache"] = {
    atomic_write = function(p, s) local f = assert(io.open(p, "wb")); f:write(s); f:close(); return true end,
    read_text = function(p) local f = io.open(p, "rb"); if not f then return nil end; local s = f:read("*a"); f:close(); return s end,
}
local CC = require("xread.cache.comic_cache")
local lfs = require("libs/libkoreader-lfs")
local dir = os.getenv("TC360_TMP")
assert(lfs.attributes(dir, "mode") == "directory")
local SIG = string.char(80, 75, 5, 6)
local function eocd(n) local b = string.char(n % 256, math.floor(n / 256) % 256); return SIG .. string.rep("\0", 4) .. b .. b .. string.rep("\0", 8) .. string.char(0, 0) end
local small = dir .. "/small.cbz"
local f = assert(io.open(small, "wb")); f:write(string.rep("x", 300) .. eocd(4)); f:close()
assert(CC.packOk(small) == true, "300B 且 EOCD 4 条目的合法小包应通过")
local tiny = dir .. "/tiny.cbz"
f = assert(io.open(tiny, "wb")); f:write(string.rep("x", 100) .. eocd(4)); f:close()
assert(CC.packOk(tiny) == false, "低于 256B 仍应拒绝")
CC.writeMan(small, { book = "book with space", chapter = "u 1", index = 1, pages = 4, total = 4, chs = 1, complete = true })
local iok, why = CC.identityOk(small, "book with space", "u 1", 1)
assert(iok == true and why == "ok", "identityOk 应与 writeMan 一样忽略空白差异: " .. tostring(why))
io.write("TC360 UNIT PASS\n")
LUA
TC360_TMP=$(mktemp -d /tmp/xread_360_dir_XXXX)
KOREADER_DIR=/opt/koreader XREAD_LUA_PATH="$PLUGIN_SRC" TC360_TMP="$TC360_TMP" \
    /opt/koreader/lib/koreader/luajit "$TMPLUA" >"$RUN_DIR/360_unit.log" 2>&1
rc=$?; cat "$RUN_DIR/360_unit.log" >>"$EMU_LOG" 2>/dev/null || true
rm -rf "$TC360_TMP" "$TMPLUA"
[ $rc -eq 0 ] || fail "TC-360 小包/身份归一无头单测未通过（见 360_unit.log）"
grep -q "TC360 UNIT PASS" "$RUN_DIR/360_unit.log" || fail "TC-360 单测未输出 TC360 UNIT PASS"

case_finish