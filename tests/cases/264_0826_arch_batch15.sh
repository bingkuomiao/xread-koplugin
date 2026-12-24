#!/bin/bash
# TC-264 0.8.26 架构收敛第十五批：统一服务命名空间 + 9 组服务迁出 XRead（159→142）
CASE_ID="264_0826_arch_batch15"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-264 0.8.26 架构收敛第十五批"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, re, subprocess
from pathlib import Path

plugin = Path(os.environ["PLUGIN_SRC"])
root = plugin.parent
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

# 1) 统一服务命名空间：旧扁平字段清零
shared = read("core/shared")
assert "services = {}" in shared and 'owned("runtime"' in shared and 'owned("session"' in shared and 'owned("tasks"' in shared and 'owned("hooks"' in shared, "SHARED 顶层命名空间未按所有权对象初始化"
prod = list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin)] + list((plugin / "dev").rglob("*.lua"))
for p in prod:
    t = p.read_text(encoding="utf-8")
    assert "SHARED.settings_log" not in t and "SHARED.book_settings" not in t, f"{p.name} 残留旧扁平服务字段"
    assert "Shared.settings_log" not in t and "Shared.book_settings" not in t, f"{p.name} 残留旧 Quick/菜单服务字段"

# 2) Plog 去掉 host:_logWrite 兼容兜底，只走服务 writer
plog = read("core/plog")
assert "host._logWrite" not in plog and "local host" not in plog, "Plog 仍保留 host 兜底"
assert "M.setWriter" in plog and "writer(need, tag, fmt, ...)" in plog, "Plog 未走服务 writer 钩子"

# 3) 新增服务全部显式注册，旧 XRead 方法定义清零
services = {
    "xread/core/settings_log.lua": ("settings_log", []),
    "xread/feature/feature_book_settings.lua": ("book_settings", ["syncOnOpenEnabled"]),
    "xread/feature/feature_font.lua": ("font", ["fontSizePref", "rememberFontSize", "applyFontSizePref"]),
    "xread/menus/cache.lua": ("cache_admin", ["cacheDepthCount", "cacheDepthLimit"]),
    "xread/session/bg_cache.lua": ("bg_cache", ["cacheHintText", "countCachedAhead", "clearComicMark"]),
    "xread/reader/reader_toolbar_ui.lua": ("page_mode", ["currentPageMode", "setupCenterTap"]),
    "xread/menus/server.lua": ("server", ["serverAddressParts", "applyServerAddress"]),
    "xread/menus/update.lua": ("boot", ["bootTarget", "applyBootTarget"]),
    "xread/cache/cover_pipeline.lua": ("cover", ["prepareCovers"]),
}
for rel, (svc, old_methods) in services.items():
    t = read(rel)
    assert f"SHARED.services.{svc} = api" in t or f"env.SHARED.services.{svc} = api" in t, f"{rel} 未注册服务 {svc}"
    for name in old_methods:
        assert f"function XRead:{name}(" not in t, f"{name} 仍是 {rel} 的 XRead 方法"
        assert f"function api.{name}(" in t, f"{rel} 缺少服务实现 api.{name}"
assert "SHARED.services.mem_guard = {" in read("main"), "memGuard 未挂到 SHARED.services.mem_guard"
assert "function XRead:memGuard(" not in read("main"), "memGuard 仍是 XRead 方法"

old_names = ("syncOnOpenEnabled", "fontSizePref", "rememberFontSize", "applyFontSizePref",
             "cacheDepthCount", "cacheDepthLimit", "cacheHintText", "countCachedAhead", "clearComicMark",
             "currentPageMode", "setupCenterTap", "serverAddressParts", "applyServerAddress",
             "bootTarget", "applyBootTarget", "memGuard", "prepareCovers")
pat = re.compile(r"self:(?:" + "|".join(old_names) + r")\s*\(")
for p in prod:
    if p.parts[-2] == "tests":
        continue
    assert not pat.search(p.read_text(encoding="utf-8")), f"{p.name} 残留旧 self: 服务调用"

# 4) 版本、棘轮收紧与语法检查
assert __import__("os").environ["XREAD_VERSION_LINE"] in read("_meta"), "版本号与 _meta.lua 不一致"
t58 = (root / "tests/cases/58_dependency_cycle_guard.sh").read_text(encoding="utf-8")
assert 'BASELINE["dep_edges_max"]' in t58 and 'BASELINE["xread_methods_max"]' in t58, "58 棘轮未收紧到 675/142"
lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("main.lua", "xread/core/shared.lua", "xread/core/plog.lua", "xread/core/settings_log.lua",
            "xread/feature/feature_book_settings.lua", "xread/feature/feature_font.lua",
            "xread/menus/cache.lua", "xread/session/bg_cache.lua", "xread/reader/reader_toolbar_ui.lua",
            "xread/menus/server.lua", "xread/menus/update.lua", "xread/cache/cover_pipeline.lua",
            "xread/menus/settings.lua", "xread/panels/book_settings_panel.lua", "xread/quick/close.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (plugin / rel)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("arch_batch15_0826=1 xread_methods<=142 edges<=675 services=10")
PY
[ "$?" -eq 0 ] || fail "0.8.26 架构收敛第十五批契约未通过"

case_finish