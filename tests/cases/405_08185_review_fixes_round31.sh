#!/bin/bash
# TC-405 0.8.185 审查修复第三十一轮：缓存管理降级路径收口。

CASE_ID="405_08185_review_fixes_round31"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-405 审查修复第三十一轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
cache = C.read_text("menus/cache", plugin)
assert "local ok_task = SHARED.services.backend.clientTask(self, \"cache.stats\"" not in cache, "缓存统计仍丢弃 clientTask task_err"
for token in (
    "local function done(ok, data)",
    "if seq ~= usage_seq or panel_closed then return end",
    "0.8.185：后台统计不可用/被禁用或失败时退回本地统计，避免“正在统计…”永久停留。",
    "local ok_s, snap = Safe.safe(computeUsage)",
    "local task, task_err = SHARED.services.backend.clientTask(self, \"cache.stats\"",
    "if not task and task_err ~= \"unavailable\" then done(false, nil) end",
):
    assert token in cache, "缓存统计降级收口缺失: " + token

for token in (
    "local function trim_fallback()",
    "0.8.185：后台回收被禁用/不可用或失败时退回当前线程回收，避免只提示不删缓存。",
    "Safe.safe(function() return ComicCache.trimGlobal(Paths.bookDir(), mb_v, nil) end)",
    "local task, task_err = SHARED.services.backend.clientTask(self, \"cache.trim\"",
    "if ok then refreshUsageAsync() else trim_fallback() end",
    "if not task and task_err ~= \"unavailable\" then trim_fallback() end",
):
    assert token in cache, "漫画缓存回收降级收口缺失: " + token

lj = "/opt/koreader/lib/koreader/luajit"
p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path("menus/cache", plugin)], capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 menus/cache: {p.stderr}"
print("review_fixes_round31_static=PASS")
PY
[ "$?" -eq 0 ] || fail "第三十一轮审查修复静态契约未通过"

echo "PASS: TC-405 static contracts"
