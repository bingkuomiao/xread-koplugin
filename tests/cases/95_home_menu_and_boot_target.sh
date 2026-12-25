#!/bin/bash
# TC-95 返回首页后系统菜单可开 + 启动加载页不放弃（0.6.218 现场补丁）
# 现场1：进书→退出→点左上角「阅读X / 插件管理」持续弹「系统菜单暂时打不开」。
# 现场2：升级重启后没有进入「加载管理」里设置的页面。
CASE_ID="95_home_menu_and_boot_target"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-95 首页系统菜单与启动加载页"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])
home = (__import__("xread_contract").resolve_path("feature/feature_home", root)).read_text(encoding="utf-8")
update = (__import__("xread_contract").resolve_path("menus/update", root)).read_text(encoding="utf-8")

# 现场1：退出 ReaderUI 后 Context/SHARED.runtime:get("ui") 可能还是已关闭的 ReaderUI，
# 必须把 KOReader 新建的 FileManager 实例纳入候选。
assert '"apps/filemanager/filemanager"' in home, "未引入 FileManager 实例"
assert "FileManager.instance" in home, "菜单候选未包含 FileManager.instance"
assert "fm_inst and fm_inst.ui" in home, "菜单候选未包含 FileManager.ui"
assert "Context.in_stack(menu.menu_container)" in home, "未校验菜单容器是否仍在栈上"
assert "menu.menu_container = nil" in home, "已关闭菜单残留的 menu_container 未清理"

# 现场2：启动首帧尚未稳定时不能一次 return 就永久放弃；首页已建也要能切到书架。
assert "local function go(attempt)" in update, "启动加载页没有重试入口"
assert "local BOOT_RETRY_MAX = 200" in update and "attempt < BOOT_RETRY_MAX" in update, "启动加载页重试窗口不足（慢设备升级重启需等待首帧稳定）"
assert 'Timer.after("menu.update.boot_retry", 0.1, function() go(attempt + 1) end, Timer.app_scope())' in update, "启动加载页未安排重试（0.6.262 起走 Timer）"
assert "UIManager:isWidgetShown(base_ui)" in update, "启动页未在 FileManager 就绪后立即进入目标页"
assert "top == self._home_view" in update and "top == self._shelf_view" in update, "未把自己的首页/书架视为根页"
assert "top == nil" in update and "self.ui or Context.current(self)" in update, "启动首帧未入栈/自身 FileManager 判定不完整"
assert 'Timer.after("menu.update.boot_start", 0.05, function() go(1) end, Timer.app_scope())' in update, "启动页首拍仍过慢"
assert "UIManager:close(self._home_view)" in update, "目标书架时未关闭已存在的首页"
assert "SHARED.services.shelf.openShelf(self)" in update, "目标书架未执行 openShelf"

print("home_menu_fm_candidate=1 boot_retry=1")
PY
[ "$?" -eq 0 ] || fail "现场补丁契约未通过"

for f in feature/feature_home menus/update; do
    out=$(/opt/koreader/lib/koreader/luajit -e "local fn,e=loadfile([[$(xread_src "$f")]]); print(fn and 'OK' or e)" 2>&1)
    [ "$out" = "OK" ] || fail "$f: $out"
done

case_finish
