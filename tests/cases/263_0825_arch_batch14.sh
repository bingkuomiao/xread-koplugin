#!/bin/bash
# TC-263 0.8.25 架构收敛第十四批：日志服务/书内设置服务移出 XRead（168→159）
CASE_ID="263_0825_arch_batch14"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-263 0.8.25 架构收敛第十四批"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path

plugin = Path(os.environ["PLUGIN_SRC"])
root = plugin.parent
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

# 1) 日志服务：4 个方法迁到 SHARED.services.settings_log，Plog 改用显式 writer 钩子
sl = read("xread/core/settings_log.lua")
for name in ("clearDebugLog", "debugLogLevel", "initLogTap", "_logWrite"):
    assert f"function XRead:{name}(" not in sl, f"{name} 仍是 XRead 方法"
assert "SHARED.services.settings_log = api" in sl, "日志服务未挂到 SHARED.services.settings_log"
for name in ("api.clearDebugLog", "api.debugLogLevel", "api.initLogTap", "api.logWrite"):
    assert f"function {name}(" in sl, f"缺少服务实现 {name}"
assert "Plog.setWriter(api.logWrite)" in sl, "Plog 未绑定日志写钩子"
assert "function M.setWriter(" in read("xread/core/plog.lua"), "Plog 缺少 setWriter"
assert "SHARED.services.settings_log.initLogTap(self)" in read("main.lua"), "main 未改用 SHARED.services.settings_log"
assert "LogApi.debugLogLevel()" in read("xread/menus/test.lua") and "LogApi.clearDebugLog()" in read("xread/menus/test.lua"), "测试管理未改用日志服务"
assert "api.logWrite(" in read("xread/quick/common.lua") and "plugin._logWrite" not in read("xread/quick/common.lua"), "quick.common 仍依赖插件 _logWrite"

# 2) 书内设置服务：5 个动作迁到 SHARED.services.book_settings，调用方显式调用
fbs = read("xread/feature/feature_book_settings.lua")
for name in ("applyParaIndent", "applyFontBold", "openProgressMode", "_uploadProgressOnExit", "rewriteZhConvertNow"):
    assert f"function XRead:{name}(" not in fbs, f"{name} 仍是 XRead 方法"
assert "SHARED.services.book_settings = api" in fbs, "书内设置服务未挂到 SHARED.services.book_settings"
for name in ("api.applyParaIndent", "api.applyFontBold", "api.openProgressMode", "api.uploadProgressOnExit", "api.rewriteZhConvertNow"):
    assert f"function {name}(" in fbs, f"缺少服务实现 {name}"
checks = {
    "xread/panels/book_settings_panel.lua": ["SHARED.services.book_settings.applyParaIndent(self)", "SHARED.services.book_settings.applyFontBold(self, true)", "SHARED.services.book_settings.rewriteZhConvertNow(self)"],
    "xread/reader/reader_night.lua": ["SHARED.services.book_settings.applyParaIndent(self)"],
    "xread/quick/reader_page.lua": ["SHARED.services.book_settings.applyFontBold(self)"],
    "xread/quick/close.lua": ["SHARED.services.book_settings.uploadProgressOnExit(self)"],
    "main.lua": ["SHARED.services.book_settings.openProgressMode(self)"],
    "xread/menus/test.lua": ["Shared.services.book_settings.openProgressMode(self)"],
}
for rel, needles in checks.items():
    t = read(rel)
    for n in needles:
        assert n in t, f"{rel} 未改用 {n}"
    for old in ("self:applyParaIndent(", "self:applyFontBold(", "self:openProgressMode(", "self:_uploadProgressOnExit(", "self:rewriteZhConvertNow("):
        assert old not in t, f"{rel} 残留旧调用 {old}"

# 3) 清理 reading_ops 死局部函数与未使用的 quick.turn 依赖
ro = read("xread/quick/reading_ops.lua")
assert "_beginChapterTurn" not in ro and "_endChapterTurn" not in ro, "reading_ops 死局部函数未清理"
assert 'require("xread.quick.turn")' not in ro, "reading_ops 未使用依赖 quick.turn 未清理"

# 4) 版本、棘轮收紧与语法检查
assert __import__("os").environ["XREAD_VERSION_LINE"] in read("_meta.lua"), "版本号与 _meta.lua 不一致"
t58 = (root / "tests/cases/58_dependency_cycle_guard.sh").read_text(encoding="utf-8")
assert 'BASELINE["dep_edges_max"]' in t58 and 'BASELINE["xread_methods_max"]' in t58, "58 棘轮未收紧到 675/142"
lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("main.lua", "xread/core/settings_log.lua", "xread/core/plog.lua", "xread/quick/common.lua",
            "xread/quick/reading_ops.lua", "xread/quick/reader_page.lua", "xread/quick/close.lua",
            "xread/feature/feature_book_settings.lua", "xread/panels/book_settings_panel.lua",
            "xread/reader/reader_night.lua", "xread/menus/test.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (plugin / rel)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("arch_batch14_0825=1 xread_methods<=159 edges<=675")
PY
[ "$?" -eq 0 ] || fail "0.8.25 架构收敛第十四批契约未通过"

case_finish