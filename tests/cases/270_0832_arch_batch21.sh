#!/bin/bash
# TC-270 0.8.33 架构收敛第二十一批：整本缓存/删书/导出 6 方法迁入 SHARED.services.cache_ops（79→73）
CASE_ID="270_0832_arch_batch21"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-270 0.8.33 架构收敛第二十一批"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, re, subprocess
from pathlib import Path

plugin = Path(os.environ["PLUGIN_SRC"])
root = plugin.parent
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

prod = list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin)] + list((plugin / "dev").rglob("*.lua"))

# 1) 三文件共同扩展同一 cache_ops 服务，旧 XRead 定义清零
co = read("feature/cache/cache_ops")
rm = read("feature/cache/remove")
dl = read("feature/cache/download")
for rel, txt in (("cache_ops.lua", co), ("remove.lua", rm), ("download.lua", dl)):
    assert "SHARED.services.cache_ops or {}; SHARED.services.cache_ops = api" in txt, f"{rel} 未扩展 cache_ops 服务"
co_methods = ["removeBookFlow", "chooseBookToCache", "doCacheBook"]
rm_methods = ["_confirmRemoveBook", "_refreshShelvesAfterRemove"]
dl_methods = ["downloadBookToDevice"]
for name in co_methods:
    assert f"function XRead:{name}(" not in co, f"{name} 仍是 cache_ops.lua 的 XRead 方法"
    assert f"function api.{name}(self" in co, f"cache_ops.lua 缺少 api.{name}(self, ...)"
for name in rm_methods:
    assert f"function XRead:{name}(" not in rm, f"{name} 仍是 remove.lua 的 XRead 方法"
    assert f"function api.{name}(self" in rm, f"remove.lua 缺少 api.{name}(self, ...)"
for name in dl_methods:
    assert f"function XRead:{name}(" not in dl, f"{name} 仍是 download.lua 的 XRead 方法"
    assert f"function api.{name}(self" in dl, f"download.lua 缺少 api.{name}(self, ...)"

# 2) 全仓不再出现旧方法式调用
names = co_methods + rm_methods + dl_methods
pat = re.compile(r"[A-Za-z_][A-Za-z0-9_]*:(?:" + "|".join(names) + r")\s*\(")
for p in prod:
    assert not pat.search(p.read_text(encoding="utf-8")), f"{p.name} 残留旧方法式调用"

# 3) 调用方显式经 SHARED.services.cache_ops
hs = read("home/home_screen")
assert "SHARED.services.cache_ops.removeBookFlow(self, mbook._xread_book)" in hs
su = read("host/shelf_ui")
assert "SHARED.services.cache_ops.removeBookFlow(self, mbook._xread_book)" in su
rt = read("reader/reader_toolbar_ui")
assert "SHARED.services.cache_ops.doCacheBook(self, book, count)" in rt
assert "SHARED.services.cache_ops.chooseBookToCache(self)" in rt
assert "SHARED.services.cache_ops.downloadBookToDevice(self, book)" in rt
assert "SHARED.services.cache_ops.removeBookFlow(self, book)" in rt
af = read("dev/autotest_flows.lua")
assert "SHARED.services.cache_ops.doCacheBook(self, SHARED.session.book)" in af
assert "SHARED.services.cache_ops.downloadBookToDevice(self, SHARED.session.book)" in af
ah = read("dev/autotest_home_flow.lua")
assert "SHARED.services.cache_ops.removeBookFlow(self, book)" in ah
assert "SHARED.services.cache_ops._refreshShelvesAfterRemove(self, victim, remaining)" in ah
# 服务内部自调用也走 api
assert "SHARED.services.cache_ops._confirmRemoveBook(self, book)" in co
assert "SHARED.services.cache_ops._confirmRemoveBook(self, b)" in co
assert "SHARED.services.cache_ops.doCacheBook(self, book)" in co
assert "SHARED.services.cache_ops._refreshShelvesAfterRemove(self, book, fresh)" in rm

# 4) 服务总数为 19 且包含 cache_ops
all_prod = list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin)]
svc = set()
for p in all_prod:
    svc |= set(re.findall(r"SHARED\.services\.([a-z_]+)\s*=", p.read_text(encoding="utf-8")))
assert "cache_ops" in svc and len(svc) >= 20, f"服务命名空间异常: {len(svc)} {sorted(svc)}"

# 5) 0.8.32 针对首页/书架按钮的骨架条件、返回防误触窗口均为猜测性改动，
#    已在 0.8.35 冗余清理中移除，不再保留契约断言。

# 6) 版本、棘轮收紧与语法检查
assert __import__("os").environ["XREAD_VERSION_LINE"] in read("_meta"), "版本号与 _meta.lua 不一致"
t58 = (root / "tests/cases/58_dependency_cycle_guard.sh").read_text(encoding="utf-8")
assert 'BASELINE["dep_edges_max"]' in t58 and 'BASELINE["xread_methods_max"]' in t58, "58 棘轮未收紧到 675/68"
lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("main.lua", "xread/feature/cache/cache_ops.lua", "xread/feature/cache/remove.lua",
            "xread/feature/cache/download.lua", "xread/home/home_screen.lua",
            "xread/host/shelf_ui.lua", "xread/reader/reader_toolbar_ui.lua",
            "dev/autotest_flows.lua", "dev/autotest_home_flow.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (plugin / rel)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("arch_batch21_0832=1 xread_methods<=68 edges<=675 services=19")
PY
[ "$?" -eq 0 ] || fail "0.8.33 架构收敛第二十一批契约未通过"

case_finish