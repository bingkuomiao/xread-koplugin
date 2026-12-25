#!/bin/bash
# TC-256 0.8.21：「关于本机」新增只读设备信息区（设备信息 / 设备固件 / 屏幕信息）
# 约束：只读展示，不出现任何重启/关机功能；新增分组后 7 行全部可见。
set -u
CASE_ID="256_0819_device_info"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-256 0.8.21 关于本机设备信息区"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta 不一致"
upd = read("menus/update") + read("menus/update_about")
assert 'title = _("设备信息")' in upd, "关于本机缺少「设备信息」分组"
for label in ("设备信息", "设备固件", "屏幕信息"):
    assert f'label = _("{label}")' in upd, f"设备信息缺「{label}」行"
dev = read("menus/updater")
assert "非 Kindle" not in upd and "非 Kindle" not in dev, "关于本机仍显示英文 Kindle 标签"
assert "/etc/prettyversion.txt" in dev, "未读取 Kindle 固件版本文件"
assert "Device:info()" in dev and "getWidth()" in dev and "getHeight()" in dev, "未使用只读设备接口"
assert "function Updater:getDeviceInfo()" in dev, "设备信息取值未收口"
assert "updater:getDeviceInfo()" in upd, "关于本机未调用设备信息读取"
about = read("menus/update_about")
for bad in ("reboot", "powerOff", "restartKindle", "shutdown"):
    assert bad not in about.lower(), f"关于本机出现禁止的重启/关机实现：{bad}"
print("device_info_contract=1")
PY
[ "$?" -eq 0 ] || fail "0.8.21 设备信息契约未通过"

export XREAD_SHOT_PATH="$EMU_LOG_DIR/256_device_info.png"
emu_start "home" "about_device_info"
emu_wait_mark "flow=about_device_info done" 150
assert_no_fatal
emu_stop

grep -qF "about_device_rows=7" "$EMU_LOG" || fail "关于本机行数不是 7"
grep -qE "about_device_model=.+" "$EMU_LOG" || fail "未记录 Kindle 型号"
grep -qE "about_device_firmware=.+" "$EMU_LOG" || fail "未记录 Kindle 固件版本"
grep -qE "about_device_firmware_show=.+" "$EMU_LOG" || fail "未记录设备固件展示值"
grep -E "about_device_firmware_show=" "$EMU_LOG" | grep -q '[()（）]' && fail "设备固件展示仍带括号内容"
grep -qF "about_device_res=1072 × 1448 · 300 PPI" "$EMU_LOG" || fail "屏幕信息显示不符合预期"

python3 - "$EMU_LOG_DIR/256_device_info.png" <<'PY'
import sys
from pathlib import Path
from PIL import Image
p = Path(sys.argv[1])
assert p.exists() and p.stat().st_size > 5000, "设备信息面板截图缺失"
im = Image.open(p).convert("L")
w, h = im.size
# 下部区域应仍有面板文字/边框，确认第三组没有被挤出屏幕
dark = sum(1 for y in range(int(h * 0.62), int(h * 0.92), 3)
           for x in range(40, w - 40, 3) if im.getpixel((x, y)) < 120)
print("256_lower_dark_pixels=%d" % dark)
assert dark > 500, "关于本机下部无内容，第三组可能被裁切"
PY
[ "$?" -eq 0 ] || fail "设备信息面板截图异常"

case_finish
emu_stop