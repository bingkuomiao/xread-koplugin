#!/bin/bash
# TC-226 0.7.89：
# ① 目录页翻页/倒序切换原地重建右侧列表与底栏页码，不再 close/reopen 整页（消除整页闪）。
# ② 正文页尾页码变化时只刷右端页码脏区，章节名/左端不落入脏区；章节变化回退整条页尾刷新。
# ③ 正文工具栏 updateFromOptions 文本变化会标脏，不再只改 TextWidget 不刷屏；首页/书架原地刷新点复核。
# ④ 解除休眠立即清失败冷却并主动探活后端（失败 2.5s 后补探一次），及时更新连接状态。
# ⑤ 版本号推进到 0.7.89。
CASE_ID="226_0789_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-226 0.7.89 目录原地翻页 + 页尾局部刷 + 醒后重连契约"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta 不一致"

cv = read("book/catalog_view")
for token in (
    "function CatalogView:setPage(new_page, new_order)",
    "function CatalogView:_fillPageRows()",
    "local ok = self:setPage(new_page, self.order)",
    "self._grid = grid",
    "self._order_btn = order_btn",
    "function() return Repaint.catalog_mode(), list_region end",
    "Repaint.setDirty(self, \"ui\", self._footer_info_region)",
    "self._footer_info_region = Geom:new{",
):
    assert token in cv, "catalog_view 缺少原地翻页契约: %s" % token
host = read("host/catalog")
assert "if not view:setPage(new_page, view.order) then cfg.reopen(new_page, cfg.order) end" in host, \
    "目录翻页回调仍直接 reopen 整页"
assert "if not view:setPage(1, next_order) then cfg.reopen(1, next_order) end" in host, \
    "目录倒序切换未走原地更新"

rf = read("reader/reader_footer")
for token in (
    "function M.repaintFooter(footer, region)",
    "function footer_partial_region(footer, ...)",
    "M.footerPartialRegion = footer_partial_region",
    "function M.lastRegion(footer)",
    "function M.partialRegionForTextChange(footer, old_text, new_text)",
    "UIManager:widgetRepaint(footer, 0, 0)",
):
    assert token in rf, "reader_footer 缺少页尾局部刷契约: %s" % token
qf = read("quick/footer")
for token in (
    "local function split_footer_text(text)",
    "Footer.footerPartialRegion(self_footer, pt, nt)",
    "Footer.repaintFooter(self_footer, region)",
    "self_footer._xread_last_footer_region = region",
    'find("    ", 1, true)',
):
    assert token in qf, "quick/footer 缺少页码局部刷契约: %s" % token
rp = read("quick/reader_page")
assert "Footer.partialRegionForTextChange(footer, prev_text, new_text)" in rp, "reader_page 未按文本差异只刷页码区域"
assert "footer:updateFooterText(false)" in rp, "reader_page 仍走整条页尾强制重绘"

tb = read("uikit/reader_toolbar")
for token in (
    "local text_changed=false",
    "if tostring(ref.text or \"\")==text then return false end",
    "if (icon_changed or text_changed) and self.panel_dimen then",
):
    assert token in tb, "reader_toolbar 更新文本未标脏: %s" % token

sl = read("menus/autosleep")
for token in (
    "M.RESUME_PROBE_KEY",
    "backend.clearBackendDown(plugin)",
    "backend.refreshConnStatus(plugin, ",
    "schedule_resume_retry(attempt)",
    "Safe.safe(function() resume_reconnect(1) end)",
):
    assert token in sl, "autosleep 醒后重连接口缺失: %s" % token
assert "pcall" not in sl, "autosleep 不得裸 pcall"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("book/catalog_view", "host/catalog", "reader/reader_footer",
            "quick/footer", "quick/reader_page", "uikit/reader_toolbar",
            "menus/autosleep", "dev/autotest_home_flow.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, root)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0789_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.89 静态契约未通过"

# 纯 Lua 单测：onResume 清冷却立即探活；首次失败安排一次 2.5s 补探；休眠取消补探。
LUA_TEST="/tmp/xread_0789_resume_test.lua"
cat > "$LUA_TEST" <<'LUA'
local plugin_root = assert(arg[1])
local timer_tasks = {}
local fake_timer = {
    after = function(key, delay, fn, scope) timer_tasks[key] = { delay = delay, fn = fn, scope = scope }; return key end,
    cancel = function(key) timer_tasks[key] = nil end,
    app_scope = function() return nil end,
}
local gsettings = { data = {} }
function gsettings:has(k) return self.data[k] ~= nil end
function gsettings:readSetting(k, d) if self.data[k] ~= nil then return self.data[k] end return d end
function gsettings:saveSetting(k, v) self.data[k] = v end
_G.G_reader_settings = gsettings
local fake_ui = {
    getElapsedTimeSinceBoot = function() return 100 end,
    suspend = function() end,
    event_hook = { register = function() end },
}
local power = { hall = false }
function power:hasHallSensor() return true end
function power:isHallSensorEnabled() return self.hall end
function power:onToggleHallSensor(on) self.hall = on and true or false end
package.preload["device"] = function() return { getPowerDevice = function() return power end, canSuspend = function() return true end } end
package.preload["ui/uimanager"] = function() return fake_ui end
package.preload["xread.core.timer"] = function() return fake_timer end
package.preload["xread.core.plog"] = function() return { dlog = function() end, dlogw = function() end } end
local function scoped_safe(fn, ...)
    if type(fn) ~= "function" then return false end
    local ok, a = pcall(fn, ...)
    if ok then return a end
    return false
end
local function err_safe(mod, op, ctx, fn, ...)
    if type(fn) ~= "function" then return false, "E", "not a function" end
    local ok, a = pcall(fn, ...)
    if ok then return true, a end
    return false, "E", tostring(a)
end
local fake_err = {
    safe = err_safe,
    scope = function() return { safe = scoped_safe, probe = function(fn, ...) return pcall(fn, ...) end } end,
}
package.preload["xread.core.err"] = function() return fake_err end
package.preload["apps/filemanager/filemanager"] = function() return {} end
package.preload["apps/reader/readerui"] = function() return {} end
package.path = plugin_root .. "/?.lua;" .. package.path
local AS = require("xread.menus.autosleep")
local p = { ui = {}, _settings = {}, clears = 0, calls = {}, keeps = {}, probe_ok = false }
function p:getSetting(k, d) local v = self._settings[k]; if v == nil then return d end return v end
function p:saveSetting(k, v) self._settings[k] = v end
local backend = {}
function backend.backendAddress(plugin) return "http://127.0.0.1:8080" end
function backend.clearBackendDown(plugin) plugin.clears = plugin.clears + 1 end
function backend.refreshConnStatus(plugin, reason, on_done, keep)
    plugin.calls[#plugin.calls + 1] = reason
    plugin.keeps[#plugin.keeps + 1] = keep
    if type(on_done) == "function" then on_done(plugin.probe_ok) end
end
local shared = { services = { backend = backend, settings_log = {
        getSetting = function(self, k, d) return self:getSetting(k, d) end,
        saveSetting = function(self, k, v) return self:saveSetting(k, v) end,
    } } }
AS.setup(p, shared)
AS.onResume()
assert(p.clears == 1, "onResume 未清后端失败冷却")
assert(p.calls[1] == "resume", "onResume 未立即发起后端探活")
assert(p.keeps[1] == true, "首次探活失败不应把顶栏判成已断开")
local pending = timer_tasks["autosleep.resume_probe"]
for attempt = 2, 4 do
    assert(pending ~= nil, "第 " .. tostring(attempt - 1) .. " 次失败未安排补探")
    timer_tasks["autosleep.resume_probe"] = nil
    assert(pending.delay == 2 * (attempt - 1), "补探延迟不是 2s/4s/6s 退避")
    pending.fn()
    assert(p.calls[attempt] == "resume_retry" .. tostring(attempt), "补探未带 retry 标记")
    assert(p.clears == attempt, "补探前未再次清冷却")
    assert(p.keeps[attempt] == (attempt < 4), "末次补探失败才应亮已断开")
    pending = timer_tasks["autosleep.resume_probe"]
end
assert(pending == nil, "末次补探失败后不应继续排重试")
AS.onSuspend()
assert(timer_tasks["autosleep.resume_probe"] == nil, "休眠时未取消醒后补探")
p._health_ok, p.calls = true, {}
AS.onResume()
assert(#p.calls == 0, "已连接状态唤醒仍重复探活")
print("resume_unit=1")
LUA
/opt/koreader/lib/koreader/luajit "$LUA_TEST" "$PLUGIN_SRC" || fail "醒后重连纯 Lua 单测未通过"
[ -f "$LUA_TEST" ] && rm -f "$LUA_TEST"

# 模拟器实跑：目录翻页原地复用列表控件 + 倒序原地切换。
emu_start "home" "catalog_page_inplace_unit"
emu_wait_mark "flow=catalog_page_inplace_unit done" 120
assert_no_fatal
emu_stop
grep -q 'flow=catalog_page_inplace_unit done .*reeded\|flow=catalog_page_inplace_unit done reused=true .*verdict=PASS' "$EMU_LOG" || fail "目录原地翻页流程未通过"
grep -E 'flow=catalog_page_inplace_unit' "$EMU_LOG" | tail -4 | while read -r l; do log "  $l"; done

case_finish