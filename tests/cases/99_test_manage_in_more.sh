#!/bin/bash
# TC-99 「测试管理」入口位置：我的首页 → 更多 → 关于本机之上；不在 KOReader 主菜单重复
CASE_ID="99_test_manage_in_more"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-99 测试管理入口位置"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])
more = (__import__("xread_contract").resolve_path("xread/menus/more.lua", root)).read_text(encoding="utf-8")
main = __import__("xread_contract").resolve_path("main.lua", root).read_text(encoding="utf-8")

test_at = more.find('SHARED.services.menu_entries.showTestManage(self)')
about_at = more.find('SHARED.services.update.showAboutPanel(self, true)')
cache_at = more.find('SHARED.services.menu_entries.showCacheManage(self)')
assert test_at > 0, "更多面板没有测试管理入口"
assert about_at > 0, "更多面板没有关于本机入口"
assert cache_at > 0, "更多面板没有缓存管理入口"
assert cache_at < test_at < about_at, "测试管理不在缓存管理/关于本机之间（应紧贴关于本机之上）"
assert main.count('SHARED.services.menu_entries.showTestManage(self)') == 0, "KOReader 主菜单仍重复保留测试管理入口"
print("test_manage_more_order=1")
PY
[ "$?" -eq 0 ] || fail "测试管理入口位置不符合要求"

for f in xread/menus/more.lua main.lua; do
    out=$(/opt/koreader/lib/koreader/luajit -e "local fn,e=loadfile([[$PLUGIN_SRC/$f]]); print(fn and 'OK' or e)" 2>&1)
    [ "$out" = "OK" ] || fail "$f: $out"
done

case_finish
