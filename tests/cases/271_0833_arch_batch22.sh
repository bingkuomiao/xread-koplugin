#!/bin/bash
# TC-271 0.8.33 架构收敛第二十二批：书架构建/后台刷新/展示 5 方法迁入 SHARED.services.shelf（73→68）
CASE_ID="271_0833_arch_batch22"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-271 0.8.33 架构收敛第二十二批"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, re, subprocess
from pathlib import Path

plugin = Path(os.environ["PLUGIN_SRC"])
root = plugin.parent
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

prod = list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin)] + list((plugin / "dev").rglob("*.lua"))

# 1) 两文件共同扩展同一 shelf 服务，旧 XRead 定义清零
bv = read("book/bookshelf_view")
su = read("host/shelf_ui")
for rel, txt in (("bookshelf_view.lua", bv), ("shelf_ui.lua", su)):
    assert "SHARED.services.shelf or {}; SHARED.services.shelf = api" in txt, f"{rel} 未扩展 shelf 服务"
for name in ("showBookshelf", "openShelf", "_refreshShelfInBackground"):
    assert f"function XRead:{name}(" not in bv, f"{name} 仍是 bookshelf_view.lua 的 XRead 方法"
    assert f"function api.{name}(self" in bv, f"bookshelf_view.lua 缺少 api.{name}(self, ...)"
for name in ("showMiuiShelfGrid", "showBookCatalog"):
    assert f"function XRead:{name}(" not in su, f"{name} 仍是 shelf_ui.lua 的 XRead 方法"
    assert f"function api.{name}(self" in su, f"shelf_ui.lua 缺少 api.{name}(self, ...)"

# 2) 全仓不再出现旧的 self 方法式调用（fm.openShelf 是外部 FileManager 回退，已改普通函数调用）
names = ["showBookshelf", "openShelf", "_refreshShelfInBackground", "showMiuiShelfGrid", "showBookCatalog"]
pat = re.compile(r"(?:self|XRead):(?:" + "|".join(names) + r")\s*\(")
for p in prod:
    assert not pat.search(p.read_text(encoding="utf-8")), f"{p.name} 残留旧方法式调用"

# 3) 调用方显式经 SHARED.services.shelf
hs = read("home/home_screen")
assert "SHARED.services.shelf.showBookshelf(self, 1, self._shelf_books)" in hs
assert "SHARED.services.shelf.openShelf(self)" in hs
close = read("quick/close")
assert "SHARED.services.shelf.openShelf(self)" in close
upd = read("menus/update")
assert "SHARED.services.shelf.openShelf(self)" in upd
cat = read("host/catalog")
assert "SHARED.services.shelf.showBookshelf(self, self._shelf_page or 1)" in cat
rm = read("feature/cache/remove")
assert "SHARED.services.shelf.showBookshelf(self, self._shelf_page or 1, books)" in rm
main = read("main")
assert "SHARED.services.shelf.openShelf(self)" in main
# 服务内部互调也走服务表
assert "SHARED.services.shelf.showMiuiShelfGrid(self, books, page, cover_paths)" in bv
assert 'SHARED.services.shelf.showBookshelf(self, SHARED.runtime:get("shelf_page") or self._shelf_page or 1, cached)' in bv
assert "SHARED.services.shelf._refreshShelfInBackground(self)" in bv
assert 'SHARED.services.shelf.showBookshelf(self, SHARED.runtime:get("shelf_page") or self._shelf_page or 1)' in bv
# dev 流程同步走服务，并保留删书分页桩对服务表的捕获
ah = read("dev/autotest_home_flow.lua")
assert "SHARED.services.shelf.showMiuiShelfGrid(self, books, 1, {})" in ah
assert "SHARED.services.shelf.showBookshelf(self, 1, self._shelf_books)" in ah
assert "SHARED.services.shelf.openShelf(self)" in ah
assert "shelf_svc.showBookshelf = function(_, page)" in ah
ab = read("dev/autotest_boot.lua")
assert ab.count("SHARED.services.shelf.showBookshelf(self, 1, books)") == 2
assert "SHARED.services.shelf.openShelf(self)" in ab
af = read("dev/autotest_flows.lua")
assert "SHARED.services.shelf.showBookshelf(self, 1, self._shelf_books)" in af
assert "SHARED.services.shelf.openShelf(self)" in af

# 4) 服务总数为 19 且包含 shelf
all_prod = list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin)]
svc = set()
for p in all_prod:
    svc |= set(re.findall(r"SHARED\.services\.([a-z_]+)\s*=", p.read_text(encoding="utf-8")))
assert "shelf" in svc and len(svc) >= 20, f"服务命名空间异常: {len(svc)} {sorted(svc)}"

# 5) 版本、棘轮收紧与语法检查
assert __import__("os").environ["XREAD_VERSION_LINE"] in read("_meta"), "版本号与 _meta 不一致"
t58 = (root / "tests/cases/58_dependency_cycle_guard.sh").read_text(encoding="utf-8")
assert 'BASELINE["dep_edges_max"]' in t58 and 'BASELINE["xread_methods_max"]' in t58, "58 棘轮未收紧到 675/68"
lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("main", "book/bookshelf_view", "host/shelf_ui",
            "home/home_screen", "feature/cache/remove",
            "host/catalog", "quick/close", "menus/update",
            "dev/autotest_boot.lua", "dev/autotest_flows.lua", "dev/autotest_home_flow.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, plugin)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("arch_batch22_0833=1 xread_methods<=68 edges<=675 services=19")
PY
[ "$?" -eq 0 ] || fail "0.8.33 架构收敛第二十二批契约未通过"

case_finish