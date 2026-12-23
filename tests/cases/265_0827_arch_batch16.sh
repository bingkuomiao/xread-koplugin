#!/bin/bash
# TC-265 0.8.33 架构收敛第十六批：页脚/漫画落点/后台缓存服务化（142→130）
CASE_ID="265_0827_arch_batch16"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-265 0.8.33 架构收敛第十六批"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, re, subprocess
from pathlib import Path

plugin = Path(os.environ["PLUGIN_SRC"])
root = plugin.parent
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

prod = list((plugin / "xread").rglob("*.lua")) + [plugin / "main.lua"] + list((plugin / "dev").rglob("*.lua"))

# 1) 新增/扩展服务全部显式注册，旧 XRead 方法定义清零
services = {
    "xread/quick/footer.lua": ("reader_footer", ["_restoreReaderFooter", "_applyReaderFooter",
        "ensureReaderFooterVisible", "_startFooterGuard", "_syncDocSpanFromToc", "_injectTocFromText"]),
    "xread/quick/landing.lua": ("comic_landing", ["_installChapterTurnBridge", "_armComicLanding",
        "_landingAtChapterEnd", "_landingAtChapterStart"]),
    "xread/session/bg_cache.lua": ("bg_cache", ["_bgFetchChapters", "startCacheMore"]),
}
for rel, (svc, old_methods) in services.items():
    t = read(rel)
    assert f"SHARED.services.{svc} = api" in t, f"{rel} 未注册服务 {svc}"
    for name in old_methods:
        assert f"function XRead:{name}(" not in t, f"{name} 仍是 {rel} 的 XRead 方法"
        assert f"function api.{name}(" in t, f"{rel} 缺少服务实现 api.{name}"

# 2) 全仓不再出现旧方法式调用（含 dev/）
old_names = ("_restoreReaderFooter", "_applyReaderFooter", "ensureReaderFooterVisible", "_startFooterGuard",
             "_syncDocSpanFromToc", "_injectTocFromText", "_installChapterTurnBridge", "_armComicLanding",
             "_landingAtChapterEnd", "_landingAtChapterStart", "_bgFetchChapters", "startCacheMore")
pat = re.compile(r"[A-Za-z_][A-Za-z0-9_]*:(?:" + "|".join(old_names) + r")\s*\(")
for p in prod:
    assert not pat.search(p.read_text(encoding="utf-8")), f"{p.name} 残留旧方法式调用"

# 3) 调用方经 SHARED.services 显式取用
assert "SHARED.services.reader_footer._applyReaderFooter(self)" in read("xread/panels/book_settings_panel.lua")
assert "SHARED.services.reader_footer._restoreReaderFooter(self)" in read("xread/quick/close.lua")
assert "SHARED.services.reader_footer._syncDocSpanFromToc(self)" in read("xread/quick/reader_page.lua")
assert "SHARED.services.comic_landing._installChapterTurnBridge(self)" in read("xread/quick/reader_page.lua")
assert "SHARED.services.bg_cache._bgFetchChapters(self" in read("xread/session/open_book.lua")
assert "SHARED.services.bg_cache._bgFetchChapters(self" in read("xread/session/prefetch.lua")
assert "SHARED.services.comic_landing._armComicLanding(self" in read("xread/session/open_chapter.lua")
assert "SHARED.services.bg_cache.startCacheMore(self" in read("xread/reader/reader_toolbar_ui.lua")

# 4) 版本、棘轮收紧与语法检查
assert __import__("os").environ["XREAD_VERSION_LINE"] in read("_meta.lua"), "版本号与 _meta.lua 不一致"
t58 = (root / "tests/cases/58_dependency_cycle_guard.sh").read_text(encoding="utf-8")
assert 'BASELINE["dep_edges_max"]' in t58 and 'BASELINE["xread_methods_max"]' in t58, "58 棘轮未收紧到 675/130"
lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("main.lua", "xread/quick/footer.lua", "xread/quick/landing.lua", "xread/session/bg_cache.lua",
            "xread/panels/book_settings_panel.lua", "xread/quick/close.lua", "xread/quick/reader_page.lua",
            "xread/reader/reader_toolbar_ui.lua", "xread/session/open_book.lua",
            "xread/session/open_chapter.lua", "xread/session/prefetch.lua", "dev/autotest_flows.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (plugin / rel)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("arch_batch16_0827=1 xread_methods<=130 edges<=675 services=16")
PY
[ "$?" -eq 0 ] || fail "0.8.33 架构收敛第十六批契约未通过"

case_finish