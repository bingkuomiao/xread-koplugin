#!/bin/bash
# TC-311 SHARED 显式所有权契约：
# ① hooks 私有注册表（register/get/has/owner/call/clear）与 owner 冲突；
# ② runtime/session/tasks 只允许 get/set；session 以独立对象 + epoch 整体替换；tasks 写入强制 owner；
# ③ 生产代码不再存在 SHARED.runtime/session/tasks/hooks 的直接字段访问（引用上限为 0）。
CASE_ID="311_0874_shared_ownership_contract"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-311 SHARED 所有权：独立会话对象、任务 owner 注册表与直接字段引用清零"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, re
from pathlib import Path
from xread_baseline import BASELINE
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return C.read_text(rel, plugin)

sh = read("core/shared")
for token in ("FIELDS =", "HOOK_NAMES =", "TASK_OWNER_GROUPS =", "TASK_OWNERS =", "STATE =",
              "HOOKS, HOOK_OWNER = {}, {}", "direct field access removed", "direct field write removed",
              "owner conflict", "unknown SHARED", "STATE.session = {}", "STATE.tasks = {}"):
    assert token in sh, f"shared.lua 缺少所有权协议标记: {token}"
for fn in ("get", "set", "owner", "clear_owner", "clear_session", "epoch"):
    assert f"{fn} = function(" in sh, f"shared.lua 缺少方法: {fn}"
m_runtime = re.search(r"runtime = \{([^}]*)\}", sh)
m_tasks = re.search(r"tasks = \{([^}]*)\}", sh)
m_session = re.search(r"session = \{([^}]*)\}", sh)
assert m_runtime and m_tasks and m_session, "shared.lua FIELDS 结构异常"
assert '"bg_dir_pids"' in m_runtime.group(1) and '"bg_dir_fail"' in m_runtime.group(1), "bg_dir 状态未归属 runtime"
assert "_bg_dir_pids" not in m_tasks.group(1) and "_bg_dir_fail" not in m_tasks.group(1), "bg_dir 状态仍残留在 tasks"

prod = [p for p in (plugin / "xread").rglob("*.lua")] + [C.resolve_path("main", plugin)]
dev = [p for p in (plugin / "dev").rglob("*.lua")] if (plugin / "dev").exists() else []
ref_re = re.compile(r"SHARED\.(runtime|session|tasks|hooks)\.([A-Za-z_][A-Za-z0-9_]*)")
counts = {"runtime": 0, "session": 0, "tasks": 0, "hooks": 0}
bad = []
for p in prod + dev:
    if p == C.resolve_path("core/shared", plugin):
        continue
    for i, line in enumerate(p.read_text(encoding="utf-8").splitlines(), 1):
        code = line.split("--", 1)[0]
        for ns, field in ref_re.findall(code):
            counts[ns] += 1
            bad.append(f"{p.relative_to(plugin)}:{i}: 直接访问 SHARED.{ns}.{field}")
caps = BASELINE["shared_refs_max"]
assert set(caps) == set(counts), "shared_refs_max 基线键不完整"
for ns, n in counts.items():
    assert n <= caps[ns], f"SHARED.{ns} 直接字段引用上涨: {n} > {caps[ns]}"
assert not any(counts.values()), f"SHARED 直接字段引用未清零: {counts}\n" + "\n".join(bad[:20])
print("shared_refs=" + ",".join(f"{k}:{v}" for k, v in counts.items()))

bg = read("session/bg_cache")
for token in ('SHARED.runtime:get("bg_dir_pids")', 'SHARED.runtime:get("bg_dir_fail")',
              'SHARED.hooks:register("cancelBgDirPrefetch", "bg_cache", cancelBgDirPrefetch)',
              'SHARED.hooks:register("primeComicSidecar", "bg_cache", primeComicSidecar)'):
    assert token in bg, f"bg_cache 缺少显式归属标记: {token}"
for rel, token in (
    ("core/settings_log", 'SHARED.hooks:register("traceStart", "settings_log", traceStart)'),
    ("feature/feature_home", 'SHARED.hooks:register("scheduleSilentOrderSync", "feature_home",'),
    ("feature/feature_home", 'SHARED.hooks:register("loginAsync", "feature_home", loginAsync)'),
    ("feature/feature_home", 'SHARED.hooks:register("fetchShelfAsync", "feature_home", fetchShelfAsync)'),
    ("feature/cache/comic_open_prefetch", 'SHARED.hooks:register("cancelComicPrefetch", "comic_open_prefetch", cancelComicPrefetch)'),
    ("session/prefetch", 'SHARED.hooks:register("cancelPrefetchCurrent", "prefetch", cancelPrefetchCurrent)'),
    ("main", 'SHARED.hooks:register("catalog_cache_notify", "main",'),
):
    assert token in read(rel), f"{rel} 缺少 hooks 注册: {token}"
assert 'SHARED.tasks:set("comic_prefetch", "_comic_job"' in read("feature/cache/comic_open_prefetch")
assert 'SHARED.tasks:set("chapter_turn", "_chapter_turning"' in read("quick/turn")
assert 'SHARED.tasks:set("open_flow", "doc_switching"' in read("feature/feature_open_html")
assert 'SHARED.runtime:set("panel"' in read("reader/reader_toolbar_ui")
PY
[ "$?" -eq 0 ] || fail "SHARED 所有权静态契约未通过"

LTMP="$(mktemp /tmp/xread_shared_ownership.XXXXXX.lua)"
trap 'rm -f "$LTMP"' EXIT
cat >"$LTMP" <<'LUA'
package.path = "./?.lua;" .. package.path
package.loaded["xread.core.trace"] = { reset = function() end }
local SH = require("xread.core.shared")
local function ok(cond, msg) if not cond then error(msg) end end

ok(SH.hooks:owner("traceStart") == nil, "初始 traceStart owner 应为空")
local seen = {}
SH.hooks:register("traceStart", "unit_a", function(_, i) seen[#seen + 1] = i; return i * 2 end)
ok(SH.hooks:owner("traceStart") == "unit_a", "register 未登记 owner")
ok(SH.hooks:has("traceStart"), "has 未识别已注册 hook")
ok(SH.hooks:call("traceStart", {}, 7) == 14 and seen[1] == 7, "call 未转发参数或返回值")
SH.hooks:register("traceStart", "unit_a", function(_, i) return i + 1 end)
ok(SH.hooks:call("traceStart", {}, 7) == 8, "同 owner 重复注册应允许更新")
local ok_conflict, err_conflict = pcall(function() SH.hooks:register("traceStart", "unit_b", function() end) end)
ok(not ok_conflict and tostring(err_conflict):find("owner conflict", 1, true), "跨 owner 重复注册必须报冲突")
local ok_direct = pcall(function() return SH.hooks.traceStart end)
ok(not ok_direct, "SHARED.hooks 字段必须保持私有")
ok(SH.hooks:clear("traceStart", "unit_b") == false and SH.hooks:has("traceStart"), "错误 owner 不应清除 hook")
ok(SH.hooks:clear("traceStart", "unit_a") == true and not SH.hooks:has("traceStart"), "正确 owner 未清除 hook")
ok(not pcall(function() SH.hooks:register("bogus", "unit_a", function() end) end), "未登记 hook 名称必须报错")

local epoch0 = SH.session:epoch()
SH.session:set("book", { name = "unit" })
SH.session:set("index", 3)
SH.tasks:set("open_flow", "doc_switching", true)
SH.tasks:set("chapter_turn", "_chapter_turning", true)
SH.tasks:set("comic_prefetch", "_comic_job", {})
SH.runtime:set("bg_dir_pids", { [11] = "bg" })
SH.runtime:set("bg_dir_fail", { unit = 1 })
ok(SH.session:get("book").name == "unit" and SH.session:get("index") == 3, "session:set/get 异常")
ok(SH.tasks:get("doc_switching") == true and SH.tasks:get("_comic_job") ~= nil, "tasks:set/get 异常")
ok(not pcall(function() return SH.session.book end), "session 直接字段访问必须报错")
ok(not pcall(function() SH.session.book = {} end), "session 直接字段写入必须报错")
ok(not pcall(function() return SH.tasks.doc_switching end), "tasks 直接字段访问必须报错")
ok(not pcall(function() SH.runtime.bg_dir_pids = {} end), "runtime 直接字段写入必须报错")
local bad_owner = pcall(function() SH.tasks:set("comic_prefetch", "doc_switching", false) end)
ok(not bad_owner, "tasks 错误 owner 写入必须报错")
ok(SH.tasks:owner("_comic_job") == "comic_prefetch" and SH.tasks:owner("_chapter_turning") == "chapter_turn", "任务 owner 归属异常")
ok(SH.tasks:clear_owner("chapter_turn") == 1 and SH.tasks:get("_chapter_turning") == nil, "clear_owner 未清理本 owner 任务")
ok(SH.tasks:get("_comic_job") ~= nil and SH.tasks:get("doc_switching") == true, "clear_owner 误清其他 owner 任务")
local old_pids = SH.runtime:get("bg_dir_pids")
SH.session:clear("unit")
ok(SH.session:epoch() == epoch0 + 1, "session:clear 未推进 epoch")
ok(SH.session:get("book") == nil and SH.session:get("index") == nil, "session:clear 未替换为空会话对象")
ok(SH.tasks:get("doc_switching") == nil and SH.tasks:get("_comic_job") == nil, "session:clear 未整体替换任务注册表")
ok(SH.runtime:get("bg_dir_pids") == old_pids and SH.runtime:get("bg_dir_pids")[11] == "bg", "runtime 进程级状态不应随会话清空")
print("shared_ownership_runtime=PASS")
LUA
( cd "$PLUGIN_SRC" && /opt/koreader/lib/koreader/luajit "$LTMP" ) || fail "SHARED 所有权运行时冒烟未通过"

case_finish