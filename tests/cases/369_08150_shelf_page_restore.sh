#!/bin/bash
# TC-369 0.8.150 从书架开书返回后保留原书架页码（跨 XRead 实例）
# 根因：_shelf_page 只 rawset 在当前实例（书架/文件管理器），进入 ReaderUI 后
#       ReaderUI 实例读不到，点击工具栏「书架」时 openShelf 回退到第 1 页。
# 修复：把 _shelf_page / _home_shelf_page 加入 main.lua 的 RUNTIME_FIELDS，
#       由 SHARED.services.plugin_runtime 跨实例共享；不改 SHARED.runtime 字段。
CASE_ID="369_08150_shelf_page_restore"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-369 0.8.150 返回书架保留原页码契约"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, re
from pathlib import Path
import xread_contract as C
plugin = Path(os.environ["PLUGIN_SRC"])
def read(key): return C.read_text(key, plugin)

main = read("main")
m = re.search(r"local RUNTIME_FIELDS = \{(.*?)\}", main, re.S)
assert m, "main.lua 缺少 RUNTIME_FIELDS"
fields = m.group(1)
assert "_shelf_page = true" in fields, "_shelf_page 未加入 RUNTIME_FIELDS，ReaderUI 实例读不到书架页码"
assert "_home_shelf_page = true" in fields, "_home_shelf_page 未加入 RUNTIME_FIELDS，返回首页也会丢首页书架页码"
assert "settings = true" in fields and "meta_cache = true" in fields, "RUNTIME_FIELDS 既有共享字段被误删"
assert "instance_mt" in main and "SHARED.services.plugin_runtime" in main, "插件跨实例共享 metatable 契约缺失"

su = read("host/shelf_ui")
assert "self._shelf_page = page_no" in su, "书架翻页未更新实例页码"
assert "on_page_changed = function(new_page, first, last, shelf_view)" in su, "书架翻页回调丢失"
bv = read("book/bookshelf_view")
assert "SHARED.services.shelf.showBookshelf(self, self._shelf_page or 1, cached)" in bv, "openShelf 缓存路径未恢复实例页码"
assert "SHARED.services.shelf.showBookshelf(self, self._shelf_page or 1, books_f, true)" in bv, "openShelf 网络路径未恢复实例页码"
assert "self._shelf_page = page" in bv, "renderBooks 未记录当前书架页码"
cat = read("host/catalog")
assert "SHARED.services.shelf.showBookshelf(self, self._shelf_page or 1)" in cat, "目录返回书架未恢复实例页码"

# 禁回旧方案：不再使用 SHARED.runtime.shelf_page 镜像
shared = read("core/shared")
assert '"shelf_page"' not in shared, "SHARED.runtime 又登记了已删除的 shelf_page 字段"
assert 'SHARED.runtime:set("shelf_page"' not in (su + bv + cat), "又改回 SHARED.runtime 页码镜像"
print("08150_shelf_page_static=PASS")
PY
[ "$?" -eq 0 ] || fail "0.8.150 书架页码跨实例静态契约未通过"

case_finish
