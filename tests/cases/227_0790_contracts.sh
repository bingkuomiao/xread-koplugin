#!/bin/bash
# TC-227 0.7.90：页面切换/更多面板消除整屏黑白闪
# ① Repaint.transition_mode：e-ink -> "[partial]"（不触发 GC16 full 反相），非 e-ink -> ui；
# ② 开书 resume_render / 换文档 settle / 回首页 unpark,resume 均走 transition_mode，不再 full_mode；
# ③ Modal 支持 dim_backdrop=false 的区域刷新；0.8.98 起贴边/半屏「更多」白天取消压暗（居中弹窗仍压暗）；
# ④ Modal/Overlay 不再在 deferred 恢复时 setDirty("all","full")；
# ⑤ 版本号推进到 0.7.90。
CASE_ID="227_0790_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-227 0.7.90 页面切换/更多面板无黑闪契约"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta 不一致"

rp = read("uikit/repaint")
for token in (
    "function M.transition_mode()",
    'if ok and eink then return "[partial]" end',
    'return "ui"',
    'M.setDirty("all", mode, region)',
    'M.setDirty("all", M.transition_mode())',
    'perf("resume_render gen=%s mode=%s"',
):
    assert token in rp, "repaint 缺少非闪切换契约: %s" % token
def func_body(text, header):
    i = text.index(header)
    j = text.find("\nfunction ", i + len(header))
    return text[i:j if j > 0 else len(text)]
resume_body = func_body(rp, "function M.resume_render")
assert "local full_pending=false" in resume_body and "if full_pending then mode=M.full_mode() end" in resume_body, "resume_render 0.8.112 碰撞合并 full_pending 放行契约缺失"
assert "M.arm_home_full(mode)" in resume_body and "M.cancel_home_full()" in resume_body, "resume_render 放行 full 未走 arm/cancel 保护"
settle_body = func_body(rp, "function M.full_if_changed")
assert "M.full_mode()" not in settle_body, "full_if_changed settle 仍在使用整屏 full_mode"
assert rp.count('M.setDirty("all", M.transition_mode())') >= 2, "resume/settle 未全部切到 transition_mode"

hv = read("home/home_view")
assert "local mode = Repaint.home_transition_mode()" in hv, "HomeView.unpark 未走昼夜感知切换模式"
assert "Repaint.home_set_dirty(live_widget)" in hv, "HomeView.resume 未走昼夜感知切换模式"
assert "local show_mode = Repaint.home_show(widget, opts.refresh_mode, widget.dimen)" in hv, "HomeView.show 未走昼夜感知切换模式"
assert "rebuilt and Repaint.full_mode()" not in hv, "HomeView 仍按 rebuilt 整屏 full"

mp = read("uikit/modal")
for token in (
    "local dim_backdrop = opts.dim_backdrop ~= false",
    "if dim_backdrop then",
    "if dim_backdrop then UICommon.dimBackdrop(bb, x, y, self.dimen.w, self.dimen.h) end",
    "local clean_region = d and d._xread_refresh_region or nil",
    "UIManager:close(d, clean_mode, clean_region)",
    "Repaint.setDirty(\"all\", clean_mode, clean_region)",
    "show_dimen = (not dim_backdrop) and d._xread_panel_rect or nil",
):
    assert token in mp, "modal 缺少无遮罩/区域刷新契约: %s" % token

ov = read("uikit/overlay")
assert 'Repaint.setDirty("all", "full")' not in ov, "overlay 解冻恢复仍是整屏 full"
assert 'Repaint.setDirty("all", Repaint.transition_mode(), restore)' in ov, "overlay 解冻恢复未走局部非闪模式"
assert "old_region = old and old._xread_refresh_region or nil" in ov, "overlay 未记录旧面板区域"

mpan = read("panels/more_panel")
assert "dim_backdrop = not flush" in mpan, "0.8.98 起贴边/半屏更多面板白天需取消全屏压暗"
assert "dim_backdrop = true" not in mpan, "更多面板不应固定全屏压暗（居中弹窗走 not flush）"

fh = read("feature/feature_home")
assert 'local mode = "full"' not in fh, "菜单关闭补刷仍固定 full"
assert "Repaint.transition_mode" in fh, "菜单关闭补刷未走 transition_mode"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("uikit/repaint", "home/home_view", "uikit/modal",
            "uikit/overlay", "panels/more_panel", "feature/feature_home",
            "menus/wallpaper_sync", "quick/reading_ops", "panels/info_panel"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, root)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0790_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.90 静态契约未通过"

# 纯 Lua 单测：真机 e-ink 模式选择为 [partial]；模拟器为非 e-ink 仍 ui。
LUA_TEST="/tmp/xread_0790_transition_test.lua"
cat > "$LUA_TEST" <<'LUA'
local plugin_root = assert(arg[1])
local fake_eink = false
package.preload["ui/uimanager"] = function() return { setDirty = function() end, _repaint = function() end } end
package.preload["xread.core.timer"] = function() return { after = function() return "t" end, cancel = function() end } end
package.preload["logger"] = function() return { info = function() end, dbg = function() end, warn = function() end } end
package.preload["ui/geometry"] = function() return { new = function(self, t) return t end } end
package.preload["xread.uikit.modal_geometry"] = function() return {} end
local function errsafe(m, op, ctx, fn, ...)
    if type(fn) ~= "function" then return false end
    local ok, a = pcall(fn, ...)
    if ok then return a end
    return false
end
local function scoped_safe(fn, ...)
    if type(fn) ~= "function" then return false end
    local ok, a = pcall(fn, ...)
    if ok then return true, a end
    return false
end
package.preload["xread.core.err"] = function()
    return {
        scope = function() return { safe = scoped_safe, probe = function(fn, ...) return pcall(fn, ...) end } end,
        probe = function(m, o, fn, ...) return pcall(fn, ...) end,
        safe = errsafe,
    }
end
package.preload["device"] = function()
    return { hasEinkScreen = function() return fake_eink end }
end
package.path = plugin_root .. "/?.lua;" .. package.path
local R = require("xread.uikit.repaint")
assert(type(R.transition_mode) == "function", "缺少 Repaint.transition_mode")
fake_eink = false
assert(R.transition_mode() == "ui", "非墨水屏应保持 ui，实际=" .. tostring(R.transition_mode()))
fake_eink = true
assert(R.transition_mode() == "[partial]", "墨水屏应返回 [partial]，实际=" .. tostring(R.transition_mode()))
assert(R.transition_mode() ~= "full", "墨水屏切换模式不得返回 full")
print("transition_unit=1")
LUA
/opt/koreader/lib/koreader/luajit "$LUA_TEST" "$PLUGIN_SRC" || fail "页面切换非闪模式纯 Lua 单测未通过"
[ -f "$LUA_TEST" ] && rm -f "$LUA_TEST"

case_finish
