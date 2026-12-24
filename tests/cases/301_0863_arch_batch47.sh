#!/bin/bash
# TC-301 0.8.63 架构第四十七批：核心纯函数下沉与工具栏亮度行拆分。
# ① local_util 的 6 个通用纯函数下沉 core/util，local_util 仅保留兼容导出与业务调用；
# ② reader_toolbar_content 的亮度行构建迁入 reader_light_control，保持零内部 require；
# ③ 收紧行数上限与总生产行数基线，并做纯 Lua 行为冒烟。
CASE_ID="301_0863_arch_batch47"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-301 0.8.63 架构第四十七批契约"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
from xread_baseline import BASELINE
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return C.read_text(rel, plugin)

for key, cap_key, cap in (
    ("core/local_util", "local_util_lines_max", 540),
    ("core/util", "core_util_lines_max", 240),
    ("uikit/reader_toolbar_content", "reader_toolbar_content_lines_max", 580),
    ("uikit/reader_light_control", "reader_light_control_lines_max", 380),
):
    p = C.resolve_path(key, plugin)
    assert p.exists(), f"模块缺失: {key}"
    n = len(p.read_text(encoding="utf-8").splitlines())
    assert BASELINE.get(cap_key) == cap, f"{cap_key} 基线未收紧到 {cap}: {BASELINE.get(cap_key)}"
    assert 0 < n <= cap, f"{key} 行数 {n} 超过上限 {cap}"

lu = read("core/local_util")
assert "local htmlEscape, visibleTextLen, looksLikeComic = XUtil.htmlEscape" in lu, "local_util 未从 core/util 解构基础纯函数"
assert "local readable_error, readable_error_parts, moveItemAfter = XUtil.readable_error" in lu, "local_util 未从 core/util 解构错误/排序纯函数"
for fn in ("htmlEscape", "visibleTextLen", "looksLikeComic", "readable_error", "readable_error_parts", "moveItemAfter"):
    assert f"local function {fn}(" not in lu, f"local_util 仍残留重复函数定义: {fn}"
for export in ("M.looksLikeComic = looksLikeComic", "M.readable_error = readable_error",
               "M.readable_error_parts = readable_error_parts", "M.moveItemAfter = moveItemAfter"):
    assert export in lu, f"local_util 兼容导出缺失: {export}"

ut = read("core/util")
assert 'require("xread.' not in ut, "core/util 不得引入内部依赖"
assert 'local _ = require("gettext")' in ut, "core/util 缺少 gettext 本地化依赖"
for fn in ("local function htmlEscape(", "local function visibleTextLen(", "local function looksLikeComic(",
           "local function readable_error(", "local function readable_error_parts(", "local function moveItemAfter("):
    assert fn in ut, f"core/util 缺少下沉纯函数: {fn}"
assert "M.htmlEscape, M.visibleTextLen, M.looksLikeComic = htmlEscape, visibleTextLen, looksLikeComic" in ut
assert "M.readable_error, M.readable_error_parts, M.moveItemAfter = readable_error, readable_error_parts, moveItemAfter" in ut
assert "function M.trimUnicodeSpaces" not in ut, "trimUnicodeSpaces 不应迁入 core/util"

lc = read("uikit/reader_light_control")
assert 'require("xread.' not in lc, "reader_light_control 不得新增内部 require"
for token in ("OffsetContainer", "local TextWidget = require(\"ui/widget/textwidget\")",
              "function M._light_row(self, root, setting, x, y, width, height)",
              "circle_icon_button(\"minus\"", "circle_icon_button(\"plus\"",
              "root[#root + 1] = OffsetContainer:new{", "M.SliderBar = SliderBar"):
    assert token in lc, f"reader_light_control 亮度行拆分缺少标记: {token}"

tb = read("uikit/reader_toolbar_content")
assert 'require("xread.' not in tb, "reader_toolbar_content 不得新增内部 require"
assert "function M._light_row(" not in tb, "reader_toolbar_content 仍残留亮度行函数体"
assert "M._light_row = LightControlModule._light_row" in tb, "reader_toolbar_content 未委托亮度行实现"
assert "OffsetContainer = OffsetContainer, }" in tb, "reader_toolbar_content 未向亮度模块注入 OffsetContainer"
assert tb.count("Safe = Safe") == 1, "reader_toolbar_content setup 依赖注入存在重复键"

prod = list((plugin / "xread").rglob("*.lua")) + [C.resolve_path("main", plugin), C.resolve_path("_meta", plugin)]
lines = sum(len(p.read_text(encoding="utf-8").splitlines()) for p in prod)
assert len(prod) == BASELINE["prod_files"], f"生产文件数漂移: {len(prod)}"
assert lines == BASELINE["prod_lines_baseline"] <= BASELINE["prod_lines_ceiling"], f"生产行数异常: {lines}"

lj = "/opt/koreader/lib/koreader/luajit"
for key in ("core/local_util", "core/util", "uikit/reader_toolbar_content", "uikit/reader_light_control", "uikit/reader_toolbar", "main"):
    p = C.resolve_path(key, plugin)
    r = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % p], capture_output=True, text=True)
    assert r.returncode == 0, f"语法错误 {key}: {r.stderr}"
print(f"batch47_static=PASS files={len(prod)} lines={lines}")
PY
[ "$?" -eq 0 ] || fail "0.8.63 架构第四十七批静态契约未通过"

LTMP="$(mktemp /tmp/xread_core_util_batch47.XXXXXX.lua)"
trap 'rm -f "$LTMP"' EXIT
cat >"$LTMP" <<'LUA'
package.path = "./?.lua;" .. package.path
package.loaded["gettext"] = function(s) return s end
local U = require("xread.core.util")

assert(U.htmlEscape("a<b>&c") == "a&lt;b&gt;&amp;c", "htmlEscape 结果不符")
assert(U.visibleTextLen("<p>abc</p>") == 3, "visibleTextLen 未剥离标签")
assert(U.visibleTextLen("a&nbsp;b&amp;c") == 3, "visibleTextLen 未处理实体")
assert(U.looksLikeComic("<p>短正文</p>", { "u1", "u2" }) == true, "looksLikeComic 少图/短文本判断失败")
assert(U.looksLikeComic("<p>短正文</p>", { "u1" }) == false, "looksLikeComic 单图应为 false")
local long = string.rep("字", 200)
assert(U.looksLikeComic("<p>" .. long .. "</p>", { "u1", "u2" }) == false, "looksLikeComic 长文本判断失败")
local msg = U.readable_error("plugins/x.lua:12: connection refused")
assert(msg == "无法连接服务器（地址或端口不通）", "readable_error 连接失败映射不符: " .. tostring(msg))
local head, tail = U.readable_error_parts(msg)
assert(head == "无法连接服务器" and tail == "（地址或端口不通）", "readable_error_parts 拆分不符")
local tabs = { { { id = "a" }, { id = "b" }, { id = "c" } } }
assert(U.moveItemAfter(tabs, "a", "b") == true, "moveItemAfter 应返回 true")
assert(tabs[1][1].id == "b" and tabs[1][2].id == "a" and tabs[1][3].id == "c", "moveItemAfter 排序结果不符")
assert(U.moveItemAfter(tabs, "missing", "b") == false, "moveItemAfter 未知键应返回 false")
print("core_util_batch47_unit=PASS")
LUA
( cd "$PLUGIN_SRC" && /opt/koreader/lib/koreader/luajit "$LTMP" ) || fail "core/util 纯函数行为冒烟未通过"

case_finish