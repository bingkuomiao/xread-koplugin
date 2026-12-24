#!/bin/bash
# TC-302 0.8.64 架构第四十八批：内部兼容出口清理。
# 清除 local_util 4 个转发导出、reader_toolbar_content 的亮度行/LightControl 转发、
# reader_toolbar.buildLightControl 兼容导出，并同步真实入口与基线（边 667→666）。
CASE_ID="302_0864_compat_cleanup"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-302 0.8.64 兼容出口清理契约"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import glob, os, re, subprocess
from pathlib import Path
from xread_baseline import BASELINE, VERSION, VERSION_LINE
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return C.read_text(rel, plugin)

assert tuple(int(x) for x in VERSION.split(".")) >= (0, 8, 64), f"版本未更新: {VERSION}"
assert VERSION_LINE in read("_meta"), f"版本基线不一致: {VERSION}"

for key, cap_key, cap in (
    ("core/local_util", "local_util_lines_max", 530),
    ("core/util", "core_util_lines_max", 180),
    ("uikit/reader_toolbar_content", "reader_toolbar_content_lines_max", 570),
    ("uikit/reader_toolbar", "reader_toolbar_lines_max", 420),
):
    p = C.resolve_path(key, plugin)
    n = len(p.read_text(encoding="utf-8").splitlines())
    assert BASELINE.get(cap_key) == cap, f"{cap_key} 基线未收紧到 {cap}: {BASELINE.get(cap_key)}"
    assert 0 < n <= cap, f"{key} 行数 {n} 超过上限 {cap}"

# 1) local_util：四个兼容转发导出清零，仅保留内部实际使用的纯函数解构
lu = read("core/local_util")
assert "local htmlEscape, visibleTextLen = XUtil.htmlEscape, XUtil.visibleTextLen" in lu
for gone in ("M.looksLikeComic = looksLikeComic", "M.readable_error = readable_error",
             "M.readable_error_parts = readable_error_parts", "M.moveItemAfter = moveItemAfter"):
    assert gone not in lu, f"local_util 仍残留兼容转发: {gone}"

# 2) core/util / core/err：错误文案归位 err，util 不再带 gettext；单消费者排序函数已内联 main
ut = read("core/util")
assert 'require("gettext")' not in ut, "core/util 不应再依赖 gettext"
for gone in ("local function readable_error(", "local function readable_error_parts(",
             "local function moveItemAfter(", "M.readable_error", "M.moveItemAfter"):
    assert gone not in ut, f"core/util 仍残留已迁出实现: {gone}"

er = read("core/err")
assert 'pcall(require, "gettext")' in er and 'local function _(s)' in er, "core/err 缺少 gettext 本地化依赖（惰性探测）"
assert "function Err.readable_error(msg)" in er and "function Err.readable_error_parts(msg)" in er, "core/err 缺少错误文案清洗导出"

main = read("main")
assert "local function move_item_after(" in main, "main 未内联单消费者 move_item_after"
assert "LocalUtil.looksLikeComic" not in main and "LocalUtil.readable_error" not in main and "LocalUtil.moveItemAfter" not in main, "main 仍引用 local_util 兼容转发"

# 3) 真实调用方改直连
shelf = read("host/shelf_ui")
assert 'require("xread.core.local_util")' not in shelf, "shelf_ui 仍依赖 local_util"
assert "Err.readable_error_parts" in shelf, "shelf_ui 未直接复用 core/err"

deps = read("session/deps")
assert "D.looksLikeComic = XUtil.looksLikeComic" in deps, "session/deps 未直取 XUtil.looksLikeComic"
assert "D.readable_error = D.Err.readable_error" in deps and "D.readable_error_parts = D.Err.readable_error_parts" in deps, "session/deps 未直取 Err 错误文案"

ph = read("core/plugin_host")
assert "ERR_TOKENS" in ph and "Err[key]" in ph, "plugin_host 未从 core/err 展开错误文案 token"

# 4) 工具栏亮度兼容出口清零，boot_manage 直接消费 reader_light_control
rtc = read("uikit/reader_toolbar_content")
assert "M._light_row =" not in rtc and "self:_light_row(" not in rtc, "reader_toolbar_content 仍保留亮度行转发/自调用"
assert "LightControlModule._light_row(self," in rtc, "reader_toolbar_content 未直接调用亮度模块"
assert "M.LightControl =" not in rtc, "reader_toolbar_content 仍保留 LightControl 兼容导出"

rt = read("uikit/reader_toolbar")
assert "buildLightControl" not in rt, "reader_toolbar 仍残留 buildLightControl 兼容出口"
assert "Content.LightControl" not in rt, "reader_toolbar 仍读取 Content.LightControl"

bm = read("menus/boot_manage")
up = read("menus/update")
assert "LightControl.buildLightControl" in bm and "Toolbar.buildLightControl" not in bm, "boot_manage 未直接调用 reader_light_control"
assert 'LightControl = require("xread.uikit.reader_light_control")' in up, "update 未直接注入 reader_light_control"
assert 'require("xread.uikit.reader_toolbar")' not in up, "update 仍为亮度控件加载整个 reader_toolbar"

# 5) 全生产代码清理残留转发
prod = list((plugin / "xread").rglob("*.lua")) + [C.resolve_path("main", plugin), C.resolve_path("_meta", plugin)]
bad_tokens = ("LocalUtil.looksLikeComic", "LocalUtil.readable_error", "LocalUtil.moveItemAfter",
              "Toolbar.buildLightControl", "self:_light_row(", "Content.LightControl",
              "M.buildLightControl =", "M.LightControl =", "M._light_row =")
for p in prod:
    rel = os.path.relpath(p, plugin).replace(os.sep, "/")
    t = p.read_text(encoding="utf-8")
    for token in bad_tokens:
        assert token not in t, f"生产代码仍残留兼容出口 {token}: {rel}"

lines = sum(len(p.read_text(encoding="utf-8").splitlines()) for p in prod)
assert len(prod) == BASELINE["prod_files"], f"生产文件数漂移: {len(prod)}"
assert lines == BASELINE["prod_lines_baseline"] <= BASELINE["prod_lines_ceiling"], f"生产行数异常: {lines}"

mods = {}
main_rel = C.resolve_path("main", plugin).relative_to(plugin).as_posix()
for p in prod:
    rel = p.relative_to(plugin).as_posix()
    mods[rel] = "main" if rel == main_rel else rel[:-4].replace("/", ".")
edges = set()
for rel, mod in mods.items():
    for dep in re.findall(r'require\("(xread[.][A-Za-z0-9_.]+)"\)', (plugin / rel).read_text(encoding="utf-8")):
        if dep != mod:
            edges.add((mod, dep))
DEP_EDGES_CAP = 666
assert BASELINE["dep_edges_max"] == DEP_EDGES_CAP, f"dep_edges_max 未收紧到 {DEP_EDGES_CAP}: {BASELINE[chr(34)+chr(100)+chr(101)+chr(112)+chr(95)+chr(101)+chr(100)+chr(103)+chr(101)+chr(115)+chr(95)+chr(109)+chr(97)+chr(120)+chr(34)]}"
assert len(edges) <= DEP_EDGES_CAP, f"内部依赖边反弹: {len(edges)}"

lj = "/opt/koreader/lib/koreader/luajit"
for key in ("core/local_util", "core/util", "core/err", "core/plugin_host", "host/shelf_ui", "session/deps",
            "uikit/reader_toolbar_content", "uikit/reader_toolbar", "menus/update", "menus/boot_manage", "main"):
    p = C.resolve_path(key, plugin)
    r = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % p], capture_output=True, text=True)
    assert r.returncode == 0, f"语法错误 {key}: {r.stderr}"
print(f"batch48_static=PASS files={len(prod)} lines={lines} edges={len(edges)}")
PY
[ "$?" -eq 0 ] || fail "0.8.64 兼容出口清理静态契约未通过"

LTMP="$(mktemp /tmp/xread_compat_cleanup_0864.XXXXXX.lua)"
trap 'rm -f "$LTMP"' EXIT
cat >"$LTMP" <<'LUA'
package.path = "./?.lua;" .. package.path
package.loaded["gettext"] = function(s) return s end
package.loaded["logger"] = { warn = function() end, info = function() end, err = function() end, dbg = function() end }
local U = require("xread.core.util")
local Err = require("xread.core.err")

assert(U.readable_error == nil and U.moveItemAfter == nil, "core/util 仍残留已迁出函数")
assert(U.htmlEscape == nil or U.visibleTextLen("<p>abc</p>") == 3, "visibleTextLen 失败")
assert(U.looksLikeComic("<p>短正文</p>", { "u1", "u2" }) == true, "looksLikeComic 失败")
local msg = Err.readable_error("plugins/x.lua:12: connection refused")
assert(msg == "无法连接服务器（地址或端口不通）", "Err.readable_error 映射不符: " .. tostring(msg))
local head, tail = Err.readable_error_parts(msg)
assert(head == "无法连接服务器" and tail == "（地址或端口不通）", "Err.readable_error_parts 拆分不符")
local timeout_msg = Err.readable_error("https://example.com:8080 timed out")
assert(timeout_msg == "连接超时（服务器无响应）", "Err.readable_error 超时映射不符: " .. tostring(timeout_msg))
print("compat_cleanup_unit=PASS")
LUA
( cd "$PLUGIN_SRC" && /opt/koreader/lib/koreader/luajit "$LTMP" ) || fail "兼容出口清理行为冒烟未通过"

case_finish
