#!/bin/bash
# TC-251 0.8.21：正文阅读工具栏最后一行「夜晚」后新增前光开关，五按钮与上一行逐列对齐
CASE_ID="251_0814_frontlight_toolbar"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-251 0.8.21 正文工具栏前光开关"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, re, subprocess
from pathlib import Path

plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

meta = read("_meta")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta.lua 不一致"
assert not __import__("xread_contract").resolve_path("xread/menus/frontlight.lua", plugin).exists(), "前光旧模块未并入 core/activity_status"

ui = read("reader/reader_toolbar_ui")
assert "ActivityStatus.frontlight_state()" in ui, "正文工具栏未探测前光状态"
assert "ActivityStatus.frontlight_toggle()" in ui, "正文工具栏未接入前光开关"
assert "LocalUtil.isLocalBook(book, SHARED and SHARED.session.local_reading)" in ui, "正文工具栏未识别本地书"
start = ui.index("local device_actions = {")
end = ui.index("local health_text = ActivityStatus.statusText", start)
block = ui[start:end]
labels = re.findall(r'label = _\("([^"]+)"\)', block)
assert labels == ["夜晚", "前光", "刷新", "书源", "设置"], f"最后一行按钮顺序不对: {labels}"
assert 'icon_on = "frontlight-on"' in block and 'icon_off = "frontlight-off"' in block, "前光按钮未区分开关图标"
assert 'active = light ~= nil and light.on == true' in block, "前光按钮未反映开启态"
assert "enabled = light ~= nil" in block, "无前光机型未禁用前光按钮"
assert 'icon = "sync", label = _("书源"), enabled = not is_local_book' in block, "本地书书源按钮未保留并置灰"
assert "if not is_local_book then\n        device_actions" not in block, "本地书仍在隐藏书源按钮"

tb = read("uikit/reader_toolbar") + read("uikit/reader_toolbar_content")
assert "entry.active == true and entry.icon_on" in tb and "entry.icon_off" in tb, "工具栏未按 active 切换前光开关图标"
assert "local item_w = math.floor(width / 5)" in tb, "设备行未按 5 列布局"
assert "if count >= 5 then item_w = math.floor(width / count) end" in tb, "5 项时未按整行等分"
assert "夜晚/前光/刷新/书源/设置" in tb, "工具栏布局注释未同步五按钮"
width, x = 720, 20
cell = width // 5
centers_top = [x + i * cell + cell / 2 for i in range(5)]
item_w = width // 5
gap = (width - item_w * 5) // 4
centers_bottom = [x + i * (item_w + gap) + item_w / 2 for i in range(5)]
assert centers_top == centers_bottom, f"五按钮列中心未对齐: {centers_top} != {centers_bottom}"

for p in list(plugin.rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin)]:
    text = p.read_text(encoding="utf-8", errors="ignore")
    assert "xread.menus.frontlight" not in text, f"{p.relative_to(plugin)} 仍引用旧前光模块"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/reader/reader_toolbar_ui.lua", "xread/uikit/reader_toolbar.lua",
            "xread/core/activity_status.lua", "xread/menus/update.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (plugin / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("frontlight_toolbar=1 labels=5")
PY
[ "$?" -eq 0 ] || fail "0.8.21 前光开关静态契约未通过"

TMPLUA=$(mktemp /tmp/xread_fl_native_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
local K = os.getenv("KOREADER_DIR")
package.path = os.getenv("XREAD_LUA_PATH") .. "/?.lua;"
    .. K .. "/lib/koreader/common/?.lua;" .. K .. "/lib/koreader/?.lua;" .. package.path
package.cpath = K .. "/lib/koreader/?.so;" .. K .. "/lib/koreader/libs/?.so;" .. package.cpath
package.loaded["logger"] = { warn = function() end, info = function() end, err = function() end, dbg = function() end }
package.loaded["gettext"] = function(s) return s end
package.loaded["ui/uimanager"] = { scheduleIn = function() end, unschedule = function() end }

local fake = { has = true, level = 8, on = true, resume = 0, off_calls = 0, on_calls = 0 }
fake.powerd = {
    fl_min = 0, fl_max = 24,
    frontlightIntensity = function() return fake.on and fake.level or 0 end,
    isFrontlightOn = function() return fake.on end,
    setIntensity = function(_, v) fake.level = v; fake.on = v > 0 end,
    turnOffFrontlight = function() fake.on = false; fake.off_calls = fake.off_calls + 1; return true end,
    turnOnFrontlight = function() fake.on = true; fake.on_calls = fake.on_calls + 1; return true end,
    updateResumeFrontlightState = function() fake.resume = fake.resume + 1 end,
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
assert(st and st.on == true and st.value == 8, "应识别原生前光开启与当前档位")
eq(FL.frontlight_toggle(), false, "原生 toggle 关灯应返回 false")
eq(fake.off_calls, 1, "应优先调用 powerd:turnOffFrontlight()")
eq(fake.on, false, "关灯后原生状态应关闭")
eq(FL.frontlight_is_on(), false, "关灯后状态查询应为关闭")
eq(FL.frontlight_toggle(), true, "原生 toggle 开灯应返回 true")
eq(fake.on_calls, 1, "应优先调用 powerd:turnOnFrontlight()")
eq(fake.level, 8, "原生开灯应保留原亮度档位")
eq(fake.resume, 2, "每次开关后应 updateResumeFrontlightState")
fake.has = false
eq(FL.frontlight_toggle(), nil, "无前光设备 toggle 应返回 nil")
io.write("OK\n")
LUA

out=$(cd "$KOREADER_DIR" && KOREADER_DIR="$KOREADER_DIR" XREAD_LUA_PATH="$PLUGIN_SRC" ./lib/koreader/luajit "$TMPLUA" 2>&1)
rc=$?
rm -f "$TMPLUA"
if [ "$rc" -ne 0 ] || [ "$out" != "OK" ]; then
    fail "前光原生开关单测失败：$(echo "$out" | tail -8)"
fi
log "  前光开关原生 turnOff/turnOn 与状态联动 PASS"

case_finish