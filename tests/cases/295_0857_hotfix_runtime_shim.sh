#!/bin/bash
# TC-295 0.8.57 真机崩溃修复 + XRead 薄适配器运行时状态服务化：
# ① reader_toolbar_content.lua 补齐 LineWidget require；
# ② reader_toolbar.lua 补齐 logger require；
# ③ reader_toolbar_ui.lua legacy quick panel 显式传 book/chapters；
# ④ main.lua 将 settings/client/三套缓存/_scheduleIdle 迁入 SHARED.services.plugin_runtime；
# ⑤ XRead: 方法数保持 7。
CASE_ID="295_0857_hotfix_runtime_shim"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-295 0.8.57 真机崩溃修复与 XRead 薄适配器"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, re, subprocess
from pathlib import Path
from xread_baseline import BASELINE, VERSION, VERSION_LINE

plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

assert VERSION_LINE in read("_meta"), f"版本来源不一致: {VERSION}"
assert 0 < BASELINE["prod_lines_baseline"] <= BASELINE["prod_lines_ceiling"], "行数基线异常"
assert BASELINE["xread_methods_max"] > 0, "XRead 方法上限异常"

content = read("uikit/reader_toolbar_content")
assert 'local LineWidget = require("ui/widget/linewidget")' in content, "content 缺少 LineWidget require"
toolbar = read("uikit/reader_toolbar")
assert 'local logger = require("logger")' in toolbar, "toolbar 缺少 logger require"
ui = read("reader/reader_toolbar_ui")
assert 'return _showLegacyQuickPanel(self, book, chapters)' in ui, "legacy quick panel 未传 book/chapters"
assert 'function _showLegacyQuickPanel(self, book, chapters)' in ui, "legacy quick panel 形参未接收 book/chapters"

main = read("main")
for token in ("SHARED.services.plugin_runtime", "RUNTIME_FIELDS", "instance_mt", "XRead.extend = function(self, o)",
              "settings = true", "chapter_cache = true", "meta_cache = true", "_scheduleIdle = true"):
    assert token in main, f"main 缺少运行时状态服务化标记: {token}"
assert "function XRead:extend" not in main, "extend 不应再计为 XRead 方法"
methods = re.findall(r"function XRead:([A-Za-z_][A-Za-z0-9_]*)", main + "\n" + "\n".join(
    p.read_text(encoding="utf-8", errors="ignore") for p in (plugin / "xread").rglob("*.lua")), re.M)
assert len(methods) <= BASELINE["xread_methods_max"], f"XRead 方法超限: {methods}"
assert len(methods) == BASELINE["xread_methods_max"], f"XRead 生命周期方法数异常: {methods}"

prod = list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin), __import__("xread_contract").resolve_path("_meta", plugin)]
lines = sum(len(p.read_text(encoding="utf-8").splitlines()) for p in prod)
assert len(prod) == BASELINE["prod_files"] and lines == BASELINE["prod_lines_baseline"], f"生产代码统计异常: {len(prod)} 文件 / {lines} 行"
lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("main", "uikit/reader_toolbar", "uikit/reader_toolbar_content", "reader/reader_toolbar_ui", "_meta"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, plugin)], capture_output=True, text=True)
    assert p.returncode == 0, f"语法错误 {rel}: {p.stderr}"
print(f"hotfix_0857=1 methods={len(methods)} files={len(prod)} lines={lines}")
PY
[ "$?" -eq 0 ] || fail "0.8.57 契约未通过"

case_finish
