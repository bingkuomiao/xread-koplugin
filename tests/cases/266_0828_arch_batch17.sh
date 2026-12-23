#!/bin/bash
# TC-266 0.8.33 架构收敛第十七批：阅读期动作与本地书链路服务化（130→115）
CASE_ID="266_0828_arch_batch17"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-266 0.8.33 架构收敛第十七批"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, re, subprocess
from pathlib import Path

plugin = Path(os.environ["PLUGIN_SRC"])
root = plugin.parent
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

prod = list((plugin / "xread").rglob("*.lua")) + [plugin / "main.lua"] + list((plugin / "dev").rglob("*.lua"))

# 1) 两组新服务显式注册，旧 XRead 方法定义清零
services = {
    "xread/quick/reading_ops.lua": ("reading_ops", ["showReadingStats", "changeFontSize", "changeLineSpacing",
        "jumpChapter", "jumpToChapter", "reloadCurrent", "refreshCurrentChapter", "syncProgress", "switchBookSource"]),
    "xread/quick/local_books.lua": ("local_books", ["openLocalBook", "_installLocalExitHome", "localShelfBook",
        "saveLocalCover", "showLocalBooks", "confirmDeleteLocalBook"]),
}
for rel, (svc, old_methods) in services.items():
    t = read(rel)
    assert f"SHARED.services.{svc} = api" in t, f"{rel} 未注册服务 {svc}"
    for name in old_methods:
        assert f"function XRead:{name}(" not in t, f"{name} 仍是 {rel} 的 XRead 方法"
        assert f"function api.{name}(" in t, f"{rel} 缺少服务实现 api.{name}"

# 2) 全仓不再出现旧方法式调用（含 dev/）
old_names = tuple(services["xread/quick/reading_ops.lua"][1] + services["xread/quick/local_books.lua"][1])
pat = re.compile(r"[A-Za-z_][A-Za-z0-9_]*:(?:" + "|".join(old_names) + r")\s*\(")
for p in prod:
    assert not pat.search(p.read_text(encoding="utf-8")), f"{p.name} 残留旧方法式调用"

# 3) 调用方经 SHARED.services 显式取用，服务内互调改走 api
assert "SHARED.services.reading_ops.showReadingStats(self)" in read("xread/home/home_screen.lua")
assert "SHARED.services.reading_ops.showReadingStats(self)" in read("xread/reader/reader_toolbar_ui.lua")
assert "SHARED.services.reading_ops.switchBookSource(self)" in read("xread/reader/reader_toolbar_ui.lua")
assert "SHARED.services.local_books.showLocalBooks(self)" in read("main.lua")
assert "SHARED.services.local_books._installLocalExitHome(self)" in read("xread/quick/reader_page.lua")
assert "SHARED.services.local_books.saveLocalCover(self, book, payload)" in read("xread/feature/cache/download.lua")
ro = read("xread/quick/reading_ops.lua")
assert "api.jumpToChapter(self, target)" in ro and "api.reloadCurrent(self)" in ro
lb = read("xread/quick/local_books.lua")
assert "api.openLocalBook(self, path" in lb and "api.saveLocalCover(self, item.shelf" in lb
assert "api.showLocalBooks(self)" in lb and "api.localShelfBook(self, title)" in lb

# 3.1) 第十六批服务化函数必须保留 self 形参（防运行期 global self 回归）
f6 = read("xread/quick/footer.lua")
for sig in ("_restoreReaderFooter", "_applyReaderFooter", "ensureReaderFooterVisible", "_startFooterGuard", "_syncDocSpanFromToc", "_injectTocFromText"):
    assert f"function api.{sig}(self)" in f6, f"reader_footer.api.{sig} 缺少 self 形参"
land = read("xread/quick/landing.lua")
assert "function api._armComicLanding(self, index, mode)" in land
assert "function api._installChapterTurnBridge(self)" in land
bg = read("xread/session/bg_cache.lua")
assert "function api._bgFetchChapters(self, book, delay, refresh)" in bg
assert "function api.startCacheMore(self, count)" in bg

# 4) 版本、棘轮收紧与语法检查
assert __import__("os").environ["XREAD_VERSION_LINE"] in read("_meta.lua"), "版本号与 _meta.lua 不一致"
t58 = (root / "tests/cases/58_dependency_cycle_guard.sh").read_text(encoding="utf-8")
assert 'BASELINE["dep_edges_max"]' in t58 and 'BASELINE["xread_methods_max"]' in t58, "58 棘轮未收紧到 675/115"
lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("main.lua", "xread/quick/reading_ops.lua", "xread/quick/local_books.lua",
            "xread/reader/reader_toolbar_ui.lua", "xread/home/home_screen.lua",
            "xread/quick/reader_page.lua", "xread/feature/cache/download.lua",
            "dev/autotest_flows.lua", "dev/autotest_home_flow.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (plugin / rel)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("arch_batch17_0828=1 xread_methods<=115 edges<=675 services=16")
PY
[ "$?" -eq 0 ] || fail "0.8.33 架构收敛第十七批契约未通过"

case_finish