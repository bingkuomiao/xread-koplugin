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
    ("core/local_util", "local_util_lines_max", 530),
    ("core/util", "core_util_lines_max", 180),
    ("uikit/reader_toolbar_content", "reader_toolbar_content_lines_max", 570),
    ("uikit/reader_light_control", "reader_light_control_lines_max", 380),
):
    p = C.resolve_path(key, plugin)
    assert p.exists(), f"模块缺失: {key}"
    n = len(p.read_text(encoding="utf-8").splitlines())
    assert BASELINE.get(cap_key) == cap, f"{cap_key} 基线未收紧到 {cap}: {BASELINE.get(cap_key)}"
    assert 0 < n <= cap, f"{key} 行数 {n} 超过上限 {cap}"

lu = read("core/local_util")
assert "local htmlEscape, visibleTextLen = XUtil.htmlEscape, XUtil.visibleTextLen" in lu, "local_util 未从 core/util 解构基础纯函数"
for fn in ("htmlEscape", "visibleTextLen", "looksLikeComic", "readable_error", "readable_error_parts", "moveItemAfter"):
    assert f"local function {fn}(" not in lu, f"local_util 仍残留重复函数定义: {fn}"
for gone in ("M.looksLikeComic = looksLikeComic", "M.readable_error = readable_error",
             "M.readable_error_parts = readable_error_parts", "M.moveItemAfter = moveItemAfter"):
    assert gone not in lu, f"local_util 仍残留兼容转发: {gone}"

ut = read("core/util")
assert 'require("xread.' not in ut, "core/util 不得引入内部依赖"
for fn in ("local function htmlEscape(", "local function visibleTextLen(", "local function looksLikeComic("):
    assert fn in ut, f"core/util 缺少下沉纯函数: {fn}"
assert "M.htmlEscape, M.visibleTextLen, M.looksLikeComic = htmlEscape, visibleTextLen, looksLikeComic" in ut
assert "function M.trimUnicodeSpaces" not in ut, "trimUnicodeSpaces 不应迁入 core/util"

er = read("core/err")
assert "function Err.readable_error(msg)" in er and "function Err.readable_error_parts(msg)" in er, "core/err 缺少错误文案清洗导出"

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
assert "M._light_row = LightControlModule._light_row" not in tb, "reader_toolbar_content 仍保留亮度行兼容转发"
assert "self:_light_row(" not in tb and "LightControlModule._light_row(self," in tb, "reader_toolbar_content 未直接调用亮度模块"
assert "M.LightControl = LightControl" not in tb, "reader_toolbar_content 仍保留 LightControl 兼容导出"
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
package.loaded["logger"] = { warn = function() end, info = function() end, err = function() end, dbg = function() end }
local U = require("xread.core.util")
local Err = require("xread.core.err")

assert(U.htmlEscape("a<b>&c") == "a&lt;b&gt;&amp;c", "htmlEscape 结果不符")
assert(U.visibleTextLen("<p>abc</p>") == 3, "visibleTextLen 未剥离标签")
assert(U.visibleTextLen("a&nbsp;b&amp;c") == 3, "visibleTextLen 未处理实体")
assert(U.looksLikeComic("<p>短正文</p>", { "u1", "u2" }) == true, "looksLikeComic 少图/短文本判断失败")
assert(U.looksLikeComic("<p>短正文</p>", { "u1" }) == false, "looksLikeComic 单图应为 false")
local long = string.rep("字", 200)
assert(U.looksLikeComic("<p>" .. long .. "</p>", { "u1", "u2" }) == false, "looksLikeComic 长文本判断失败")
local msg = Err.readable_error("plugins/x.lua:12: connection refused")
assert(msg == "无法连接服务器（地址或端口不通）", "readable_error 连接失败映射不符: " .. tostring(msg))
local head, tail = Err.readable_error_parts(msg)
assert(head == "无法连接服务器" and tail == "（地址或端口不通）", "readable_error_parts 拆分不符")
print("core_util_err_batch47_unit=PASS")
LUA
( cd "$PLUGIN_SRC" && /opt/koreader/lib/koreader/luajit "$LTMP" ) || fail "core/util 与 core/err 行为冒烟未通过"

case_finish
