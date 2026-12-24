#!/bin/bash
# TC-312 0.8.75：密码锁屏/密码修改移回插件管理休眠管理下方，区域名锁屏管理；维护管理仅保留后端壁纸文件同步。
CASE_ID="312_0875_lock_screen_layout"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-312 0.8.75 锁屏管理移回插件管理"

python3 - "$PLUGIN_SRC" <<'PY'
import os, subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta 不一致"

boot = read("menus/boot_manage")
for token in (
    'MB.group_title(_("休眠管理"))',
    'MB.group_title(_("锁屏管理"))',
    'MB.row(_("密码锁屏")',
    'MB.row(_("密码修改")',
    "SHARED.services.pinlock.open_setup(self",
    "syncPinRows()",
    "Repaint.region_of(pin_row, pin_change_row)",
):
    assert token in boot, "插件管理缺少锁屏管理契约: %s" % token
assert 'MB.row(_("修改密码")' not in boot, "修改密码标签未改名为密码修改"
assert boot.index('MB.group_title(_("休眠管理"))') < boot.index('MB.group_title(_("锁屏管理"))') < boot.index('MB.group_title(_("亮度调节"))'), "锁屏管理未位于休眠管理下方、亮度调节上方"
assert boot.index('MB.group_title(_("锁屏管理"))') < boot.index('MB.row(_("密码锁屏")') < boot.index('MB.row(_("密码修改")'), "锁屏管理行顺序不对"

maint = read("menus/test")
assert 'local wall_label = _("后端壁纸文件")' in maint and "Shared.services.menu_entries.syncWallpapers(self)" in maint, "维护管理缺少后端壁纸文件同步"
assert 'local device_card = card{ wall_row, open_row, power_row }' in maint, "维护管理设备卡未仅保留壁纸同步"
assert "pinlock" not in maint and '密码锁屏' not in maint and '修改密码' not in maint and '密码修改' not in maint, "维护管理仍残留锁屏管理内容"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("menus/test", "menus/boot_manage", "_meta"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, root)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0875_lock_screen_layout=1")
PY
[ "$?" -eq 0 ] || fail "0.8.75 锁屏管理布局契约未通过"

case_finish
