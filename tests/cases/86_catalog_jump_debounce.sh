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
# 0.6.261 起定时器统一走 Timer.after（UIManager:scheduleIn 被收口），窗口值仍是 0.12
assert "0.12, function()" in main, "合帧窗口不是 120ms"
assert "SHARED.services.catalog.queueCatalogJump(self, view, book, chapters, i)" in main, "目录 on_select 未接入合帧"
# 0.7.19：两套目录构建合并成 openCatalogView，统一一处接入合帧即可
assert main.count("SHARED.services.catalog.queueCatalogJump(self, view, book, chapters, i)") == 1, "目录统一入口未接入合帧（应恰好一处）"
assert "if not p or (p.view and p.view._closed) then return end" in main, "目录已关闭时仍会执行待处理跳章"
print("catalog_jump_debounce=1")
PY
[ "$?" -eq 0 ] || fail "目录点章合帧契约未通过"

case_finish
