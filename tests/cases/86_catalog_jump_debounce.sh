#!/bin/bash
# TC-86 目录点章合帧（0.6.215 P0）
# 验收：目录 on_select 不再直接换章，先入 pending；120ms 内连点只执行最后一章。
CASE_ID="86_catalog_jump_debounce"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-86 目录点章合帧"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
# 0.6.287：目录入口（showReaderCatalog / queueCatalogJump）已从 main.lua 搬到
# xread/host/catalog.lua，合帧断言改读该文件。
main = (__import__("xread_contract").resolve_path("host/catalog", sys.argv[1])).read_text(encoding="utf-8")

assert "function api.queueCatalogJump(self, view, book, chapters, i)" in main, "缺少目录点章合帧入口"
assert "self._catalog_jump_pending = { view = view, book = book, chapters = chapters, i = i }" in main, "pending 未记录最后一章"
assert "function api.cancelCatalogJump(self)" in main, "缺少取消目录点章入口"
assert "0.02, function()" in main and "0.12, function()" not in main, "合帧窗口应缩短为 20ms"
assert "self._catalog_jump_timer_key = Timer.after(Timer.key_for(self, \"catalog.jump_debounce\"), 0.02, function()" in main, "未保存真实定时器返回 key"
assert "api.cancelCatalogJump(self)" in main[main.index("local function openCatalogView"):main.index("local function openCatalogView") + 200], "重开目录未取消旧点章"
assert "on_back = function(view)\n            api.cancelCatalogJump(self)" in main, "返回目录未取消挂起点章"
assert "on_lifecycle_close = LC and function() api.cancelCatalogJump(self)" in main, "目录生命周期关闭未取消挂起点章"
assert "SHARED.services.catalog.queueCatalogJump(self, view, book, chapters, i)" in main, "目录 on_select 未接入合帧"
# 0.7.19：两套目录构建合并成 openCatalogView，统一一处接入合帧即可
assert main.count("SHARED.services.catalog.queueCatalogJump(self, view, book, chapters, i)") == 1, "目录统一入口未接入合帧（应恰好一处）"
assert "end, view and view.lifecycle_scope or" in main, "目录点章定时器未绑定目录 lifecycle scope"
print("catalog_jump_debounce=1")
PY
[ "$?" -eq 0 ] || fail "目录点章合帧契约未通过"

case_finish
