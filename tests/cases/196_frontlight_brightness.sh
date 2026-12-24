#!/bin/bash
# TC-196 插件管理亮度调节 + 菜单改名 + 关于本机提示文案（0.7.28）
# 覆盖：更多菜单「系统管理/插件管理」改名、关于本机提示文案原文、
#       Kindle 前光能力探测/亮度设置夹取与异常兜底、面板接入亮度调节区域。
CASE_ID="196_frontlight_brightness"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-196 插件管理亮度调节与文案契约"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os
plugin = os.environ["PLUGIN_SRC"]
def read(rel):
    p = __import__("xread_contract").resolve_path(rel, plugin)
    return str(p), p.read_text(encoding="utf-8")

_, more = read("menus/more")
assert 'label = _("系统管理"), icon = "ko-reader"' in more, "「系统管理」缺少小号 KOReader 图标"
assert 'label = _("插件管理"), icon = "puzzle"' in more, "「插件管理」未沿用 puzzle 图标"
assert 'label = _("加载管理")' not in more, "更多菜单仍残留「加载管理」"
assert more.find('label = _("系统管理")') < more.find('label = _("插件管理")'), "系统管理/插件管理顺序不对"

_, update = read("menus/update")
_, about = read("menus/update_about")
_, bootm = read("menus/boot_manage")
panel = update + about + bootm
hint = "优先请求后端版本校验；后端不可访问或不存在更新时，加载 xread/update/local 本地安装包（zip 为测试版本，tar.gz 为正式发布版本），校验确认后自动安装并重启。"
assert hint in about, "关于本机提示文案不是要求原文"
old_hint = "优先从服务端检查更新；不可用或无新版时"
assert old_hint not in about, "关于本机仍残留旧提示文案"
assert 'title = _("插件管理")' in panel, "改名后的插件管理页标题不对"
assert 'MB.group_title(_("亮度调节"))' in panel, "插件管理页缺少「亮度调节」区域"
assert "enabled = light_supported" in panel and "本机不支持亮度调节。" in panel, "无前光设备未展示亮度调节禁用态"
assert "Frontlight.frontlight_state()" in panel and "LightControl.buildLightControl" in panel, "亮度调节未接入前光探测/控件"
assert "require(\"xread.core.activity_status\")" in update, "update 未接入 ActivityStatus 前光能力"

_, toolbar = read("uikit/reader_light_control")
_, tb_parent = read("uikit/reader_toolbar")
assert "M.buildLightControl = LightControl.buildLightControl" not in tb_parent, "reader_toolbar 仍保留亮度控件兼容导出"
assert "Content.LightControl" not in tb_parent, "reader_toolbar 仍读取内容模块的 LightControl 兼容导出"
assert 'LightControl = require("xread.uikit.reader_light_control")' in update, "update 未直接注入 reader_light_control"
assert "function M.buildLightControl(opts)" in toolbar, "缺少亮度滑条控件构造入口"
assert "circle_icon_button(\"minus\"" in toolbar and "circle_icon_button(\"plus\"" in toolbar, "亮度控件缺少 +/- 圆形按钮"

path, fl = read("core/activity_status")
assert "Device:hasFrontlight()" in fl, "未用 Device:hasFrontlight 判断机型支持"
assert "fl_min" in fl and "fl_max" in fl, "未读取前光档位范围"
assert "setIntensity" in fl and "updateResumeFrontlightState" in fl, "未调用前光设置/状态同步"
assert "frontlight_toggle" in fl, "缺少前光开关能力"
assert "pcall" not in fl, "前光能力不应裸用 pcall（走 core.err Safe.safe）"
print("contract=OK")
PY
[ "$?" -eq 0 ] || fail "0.7.28 契约检查未通过"

TMPLUA=$(mktemp /tmp/xread_fl_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
local K = os.getenv("KOREADER_DIR")
package.path = os.getenv("XREAD_LUA_PATH") .. "/?.lua;"
    .. K .. "/lib/koreader/common/?.lua;" .. K .. "/lib/koreader/?.lua;" .. package.path
package.cpath = K .. "/lib/koreader/?.so;" .. K .. "/lib/koreader/libs/?.so;" .. package.cpath
package.loaded["logger"] = { warn = function() end, info = function() end, err = function() end, dbg = function() end }
package.loaded["gettext"] = function(s) return s end
package.loaded["ui/uimanager"] = { scheduleIn = function() end, unschedule = function() end }

local fake = {
    has = true,
    intensity = 5,
    set_calls = {},
    resume = 0,
    fail_set = false,
}
fake.powerd = {
    fl_min = 0, fl_max = 24,
    frontlightIntensity = function(self) return fake.intensity end,
    setIntensity = function(self, v)
        if fake.fail_set then error("lipc failed") end
        fake.intensity = v
        fake.set_calls[#fake.set_calls + 1] = v
    end,
    updateResumeFrontlightState = function(self) fake.resume = fake.resume + 1 end,
}
fake.hasFrontlight = function() return fake.has end
fake.getPowerDevice = function() return fake.powerd end
package.loaded["device"] = fake

local FL = require("xread.core.activity_status")
local function fail(msg) io.write("FAIL: " .. msg .. "\n"); os.exit(1) end
local function eq(a, b, msg)
    if a ~= b then fail(string.format("%s（实际 %s，期望 %s）", msg, tostring(a), tostring(b))) end
end

local st = FL.frontlight_state()
assert(st, "有前光设备应返回状态")
eq(st.min, 0, "min 档位")
eq(st.max, 24, "max 档位")
eq(st.value, 5, "当前亮度")
assert(FL.frontlight_is_on(st) == true, "有亮度时前光应为开启")
eq(FL.frontlight_set(st, 30), 24, "超过上限应夹到 max")
eq(fake.intensity, 24, "应调用 setIntensity(24)")
eq(st.value, 24, "state.value 应同步")
eq(FL.frontlight_set(st, -3), 0, "低于下限应夹到 min")
eq(FL.frontlight_set(st, 12.6), 13, "小数应四舍五入")
eq(fake.resume, 3, "每次设置后应 updateResumeFrontlightState")
fake.fail_set = true
eq(FL.frontlight_set(st, 10), false, "setIntensity 异常应安全返回 false")
eq(st.value, 13, "异常时不应改坏 state.value")

fake.fail_set = false
eq(FL.frontlight_toggle(), false, "无原生关灯接口时 toggle 应能关灯并返回 false")
eq(fake.intensity, 0, "关灯应把亮度置到 min")
eq(FL.frontlight_is_on(), false, "关灯后状态应为关闭")
eq(FL.frontlight_toggle(), true, "再次 toggle 应恢复开启并返回 true")
eq(fake.intensity, 13, "开灯应恢复关灯前亮度")
eq(st.value, 13, "state.value 保持最近一次有效值")

fake.has = false
eq(FL.frontlight_state(), nil, "无前光设备应返回 nil")
eq(FL.frontlight_toggle(), nil, "无前光设备 toggle 应返回 nil")
fake.has = true
fake.powerd.fl_max = 0
eq(FL.frontlight_state(), nil, "档位范围无效应返回 nil")
fake.powerd.fl_max = 24
fake.powerd.setIntensity = nil
eq(FL.frontlight_state(), nil, "缺少 setIntensity 应返回 nil")
io.write("OK\n")
LUA

out=$(cd "$KOREADER_DIR" && KOREADER_DIR="$KOREADER_DIR" XREAD_LUA_PATH="$PLUGIN_SRC" ./lib/koreader/luajit "$TMPLUA" 2>&1)
rc=$?
rm -f "$TMPLUA"
if [ "$rc" -ne 0 ] || [ "$out" != "OK" ]; then
    fail "frontlight 模块单测失败：$(echo "$out" | tail -8)"
fi
log "  前光能力探测 / 档位夹取 / 异常兜底 PASS"

case_finish