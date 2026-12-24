#!/bin/bash
# TC-311 0.8.74：更多菜单「测试管理」改名「维护管理」；维护管理设备区含后端壁纸文件同步；插件管理分区间距加大。
CASE_ID="311_0874_maintenance_layout"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-311 0.8.74 维护管理布局与插件管理间距"

python3 - "$PLUGIN_SRC" <<'PY'
import os, subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta.lua 不一致"

more = read("menus/more")
assert 'label = _("维护管理")' in more and 'icon = "diagnostics"' in more, "更多菜单缺少「维护管理」入口"
assert 'label = _("测试管理")' not in more, "更多菜单仍残留「测试管理」文案"

test = read("menus/test")
assert "维护管理：" in test, "维护管理页头注释未同步"
assert 'title = _("维护管理")' in test, "维护管理弹窗标题未改名"
assert 'title = _("测试管理")' not in test, "维护管理弹窗仍残留旧标题"
for token in (
    'local wall_label = _("后端壁纸文件")',
    'text = _("同步")',
    "MB.ctl_row(wall_label, wall_btn)",
    "SHARED.services.menu_entries.syncWallpapers(self)",
    "local device_card = card{ wall_row, open_row, power_row }",
):
    assert token in test, "维护管理设备区缺少背板壁纸同步: %s" % token
assert 'pinlock' not in test and '密码锁屏' not in test and '修改密码' not in test, "维护管理不应保留锁屏配置"

boot = read("menus/boot_manage")
assert "屏保管理" not in boot, "插件管理仍残留屏保管理区域"
assert "local section_gap = Screen:scaleBySize(14)" in boot and "local hint_gap = Screen:scaleBySize(4)" in boot, "插件管理分区间距未加大"
assert boot.count("VerticalSpan:new{ width = section_gap }") == 4, "插件管理分区标题前未统一使用加大间距"
assert "gap_top = Screen:scaleBySize(8)" in boot, "插件管理分区标题上边距未加大"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/menus/more.lua", "xread/menus/test.lua", "xread/menus/boot_manage.lua", "_meta.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0874_maintenance_layout=1")
PY
[ "$?" -eq 0 ] || fail "0.8.74 维护管理布局契约未通过"

case_finish
