#!/bin/bash
# TC-341 0.8.130：白天 Kindle 图片屏保休眠/唤醒白变黑闪与书级夜晚菜单黑白闪修复契约
CASE_ID="341_08130_saver_reader_night_flash"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-341 0.8.130 屏保与书级夜晚无闪契约"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return C.read_text(rel, plugin)

version = read("_meta").split('version = "')[1].split('"')[0]
assert tuple(int(x) for x in version.split(".")) >= (0, 8, 130), f"版本号低于 0.8.130：{version}"

rp = read("uikit/repaint")
for token in (
    "function M.set_book_night_dark(dark)",
    "function M.begin_quiet_gc16()",
    "function M.end_quiet_gc16(window)",
    "function M.quiet_gc16_active()",
    "if not M.night_eink() and not quiet_gc16_active() then return orig_ui",
    'if w.name == "xread_home" then return false end',
    'if w.name == "ReaderUI" or (w.document and w.document.file) then return true end',
):
    assert token in rp, "repaint 缺少 0.8.130 无闪契约: %s" % token
assert rp.count("if quiet_gc16_active() then") >= 2, "昼夜两条 dispatch 分支未都接入 quiet GC16"
assert rp.index('if _home_full_once and mode == "full" then') < rp.index('if quiet_gc16_active() then'), \
    "首页 full 放行仍须早于 quiet 降级"

rn = read("reader/reader_night")
assert "Repaint.set_book_night_dark(dark)" in rn, "书级夜晚状态未同步给 Repaint"
assert "Repaint.begin_quiet_gc16()" in rn and "Repaint.end_quiet_gc16(2)" in rn, "书级夜晚切换未走 GC16 无闪窗口"

tb = read("uikit/reader_toolbar")
assert 'if label == "夜晚" or label == "更多" then direct = true end' in tb, "工具栏夜晚未走直接切换，仍残留延迟 after_close 多拍刷新"
assert 'if label == "夜晚" then' in tb and "return true" in tb, "夜晚直接切换后未跳过额外 resume/commit"
assert "if type(action) == \"function\" then" in tb and "DialogTransition.cancel_pending()" in tb, \
    "纯收起菜单未跳过 after_close 旧区恢复"

pin = read("menus/pinlock")
assert "local function is_kindle_image(saver)" in pin, "屏保 quiet 判定缺少 Kindle 图片屏保识别"
assert "Screensaver.close_widget = function" in pin, "唤醒关闭屏保未结束 quiet GC16"
assert pin.count("quiet_end(5)") >= 3, "屏保 show/close/close_widget 的 quiet 窗口未覆盖 Kindle 3s 延迟 full"
assert "Repaint.begin_quiet_gc16" in pin and "Repaint.end_quiet_gc16" in pin, "屏保守卫未接入 quiet GC16"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("uikit/repaint", "uikit/reader_toolbar", "reader/reader_night", "menus/pinlock"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(rel, plugin)], capture_output=True, text=True)
    assert p.returncode == 0, f"语法错误 {rel}: {p.stderr}"
print("08130_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.130 无闪静态契约未通过"

cat > /tmp/xread_08130_quiet_gc16.lua <<'LUA'
local plugin_root = assert(arg[1])
local modes, waves = {}, {}
local UIManager = {
    _window_stack = {},
    _refresh_stack = {},
    _repaint = function() end,
}
local function record(mode) modes[#modes + 1] = mode end
UIManager._refresh = function(_, mode) record(mode) end
UIManager.setDirty = function(self, _, mode) return self:_refresh(mode) end
UIManager.show = function(self, _, mode) return self:_refresh(mode) end
package.preload["ui/uimanager"] = function() return UIManager end
package.preload["xread.core.timer"] = function() return {
    after = function() return "t" end, cancel = function() end, after_global = function() return "t" end,
} end
package.preload["logger"] = function() return { info = function() end, dbg = function() end, warn = function() end } end
package.preload["ui/geometry"] = function() return { new = function(self, t) return t end } end
package.preload["xread.uikit.modal_geometry"] = function() return {} end
local function scoped_safe(fn, ...)
    if type(fn) ~= "function" then return false end
    local ok, a = pcall(fn, ...)
    if ok then return true, a end
    return false
end
package.preload["xread.core.err"] = function()
    return { scope = function() return { safe = scoped_safe, probe = function(fn, ...) return pcall(fn, ...) end } end,
        probe = function(m, o, fn, ...) return pcall(fn, ...) end,
        safe = function(m, op, ctx, fn, ...) if type(fn) ~= "function" then return false end local ok, a = pcall(fn, ...); if ok then return a end; return false end }
end
local screen = { night_mode = false, waveform_ui = 3, waveform_full = 2,
    refreshUIImp = function(self) waves[#waves + 1] = self.waveform_ui end }
local device = { hasEinkScreen = function() return true end, screen = screen }
package.preload["device"] = function() return device end
package.path = plugin_root .. "/?.lua;" .. package.path
local R = require("xread.uikit.repaint")
R.disable_auto_full_refresh()
local reader = { widget = { name = "ReaderUI", document = { file = "/books/a.txt" } } }
local home = { widget = { name = "xread_home" } }

-- 1) 书级夜晚（全局未反色）：当前在阅读器时按夜间处理，full 降为 ui 且 ui 换 GC16。
UIManager._window_stack = { reader }
R.set_book_night_dark(true)
assert(R.night_eink() == true, "书级深色在阅读器顶层未识别为夜间")
R.commit()
assert(modes[#modes] == "ui", "书级夜晚 commit 仍发 full，实际=" .. tostring(modes[#modes]))
screen:refreshUIImp(0, 0, 10, 10, false)
assert(waves[#waves] == screen.waveform_full and screen.waveform_ui == 3, "书级夜晚 ui 未临时换 GC16 并恢复")

-- 2) 回到首页：书级深色标记不得污染首页刷新策略。
UIManager._window_stack = { reader, home }
assert(R.night_eink() == false, "首页顶层不应按书级夜晚处理")
R.commit()
assert(modes[#modes] == "full", "首页白天 full 被书级夜晚误降级")
screen:refreshUIImp(0, 0, 10, 10, false)
assert(waves[#waves] == 3, "首页白天 ui 波形被误换")

-- 3) quiet GC16：首页白天/屏保过渡窗口内 full 降 ui、ui 换 GC16，窗口结束恢复。
R.begin_quiet_gc16()
assert(R.quiet_gc16_active() == true, "begin_quiet_gc16 未生效")
R.commit()
assert(modes[#modes] == "ui", "quiet 期间首页 full 未降级")
screen:refreshUIImp(0, 0, 10, 10, false)
assert(waves[#waves] == screen.waveform_full, "quiet 期间 ui 未换 GC16")
R.end_quiet_gc16(0)
assert(R.quiet_gc16_active() == false, "quiet 窗口未按预期结束")
R.commit()
assert(modes[#modes] == "full", "quiet 结束后首页 full 未恢复")
screen:refreshUIImp(0, 0, 10, 10, false)
assert(waves[#waves] == 3, "quiet 结束后 ui 波形未恢复")

-- 4) 书级夜晚与 quiet 叠加仍只走 GC16 非闪。
R.set_book_night_dark(true)
UIManager._window_stack = { reader }
R.begin_quiet_gc16()
R.commit()
assert(modes[#modes] == "ui", "书级夜晚+quiet 仍出现 full")
screen:refreshUIImp(0, 0, 10, 10, false)
assert(waves[#waves] == screen.waveform_full, "书级夜晚+quiet 未走 GC16")
R.clear_quiet_gc16()
print("08130_quiet_gc16_unit=1")
LUA
/opt/koreader/lib/koreader/luajit /tmp/xread_08130_quiet_gc16.lua "$PLUGIN_SRC"
[ "$?" -eq 0 ] || fail "0.8.130 quiet GC16 纯 Lua 单测未通过"

/opt/koreader/lib/koreader/luajit "$TESTS_DIR/lib/saver_white_flash_unit_test.lua" "$PLUGIN_SRC"
[ "$?" -eq 0 ] || fail "0.8.130 屏保 quiet GC16 单测未通过"

case_finish
