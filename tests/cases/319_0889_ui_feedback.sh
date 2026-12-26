#!/bin/bash
# TC-319 0.8.89：真机 UI 反馈三项（简繁分段反色 + 页面类型改名 / 合盖休眠与密码锁屏开关 / 设备固件格式化）。
CASE_ID="319_0889_ui_feedback"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-319 0.8.89 三项真机 UI 调整"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

assert os.environ["XREAD_VERSION_LINE"] in read("_meta"), "版本号与 _meta 不一致"
bsp = read("panels/book_settings_panel")
assert 'ctlRow(_("页面类型")' in bsp, "书籍类型文案未改为页面类型"
assert 'ctlRow(_("简繁转换"), segmented(ZH_OPTIONS, zhMode(self), function(key, setActive)' in bsp, \
    "简繁转换分段控件缺失"
assert 'zh_pending = true\n            if setActive then setActive(key) end\n        end, true))' in bsp, \
    "简繁转换分段未启用黑底白字选中样式"
assert "书籍类型" not in bsp, "正文设置页仍残留书籍类型文案"
boot = read("menus/boot_manage")
assert 'cover_supported and (cover_on_now and _("开") or _("关")) or _("本机不支持")' in boot, \
    "开合盖休眠未改为开/关开关样式"
assert '{ value_bold = cover_supported })' in boot, "开合盖休眠开关不应保留箭头或未加粗值"
assert 'pin_state.lock_value, function()' in boot and '{ value_bold = true })\n    pin_change_row' in boot, \
    "密码锁屏未改为无箭头开关样式"
assert 'MB.row(_("密码修改"), pin_state.change_value, function()' in boot and \
    '{ value_bold = true, arrow = true })' in boot, "密码修改行箭头样式被破坏"
pin = read("menus/pinlock")
assert 'lock_value = _("关"), change_value = _("设置")' in pin, "无 PIN 时锁屏开关未显示关"
assert 'lock_value = runtime.enabled and _("开") or _("关")' in pin, "PIN 锁屏开关状态文案不是开/关"
about = read("menus/update_about")
assert 'gsub("%s*%b()", ""):gsub("%s*（.-）", "")' in about, "设备固件未去除括号内容"
assert 'match("^[Vv]%d")' in about and 'match("^%d")' in about, "设备固件未按版本号补齐 v 前缀"
assert 'key = "device_firmware"' in about, "设备固件展示行缺少可验证 key"
assert "device_firmware_show=" in (plugin / "dev/autotest_home_flow.lua").read_text(), \
    "设备固件展示值未纳入模拟器日志"
flows = (plugin / "dev/autotest_flows.lua").read_text()
assert 'has_text(_("页面类型"))' in flows, "正文设置模拟器流程未同步页面类型文案"
for rel in ("panels/book_settings_panel", "menus/boot_manage", "menus/pinlock",
            "menus/update_about", "dev/autotest_flows.lua"):
    p = subprocess.run(["/opt/koreader/lib/koreader/luajit", "-e",
                        "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0889_ui_feedback_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.89 UI 调整静态契约未通过"

/opt/koreader/lib/koreader/luajit "$TESTS_DIR/lib/pinlock_unit_test.lua" "$PLUGIN_SRC" \
    || fail "PIN 锁屏单测未通过"

case_finish