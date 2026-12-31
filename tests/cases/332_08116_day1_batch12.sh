#!/bin/bash
# TC-332 0.8.116 第1天：P0 基线 + Batch 1 交互快赢 (C1/C3/C4/E1-E5) + Batch 2 耗电止血 (G1-G3)
CASE_ID="332_08116_day1_batch12"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-332 0.8.116 Batch1+2 定向契约"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

root = Path(os.environ["PLUGIN_SRC"])
def read(rel): return C.read_text(rel, root)

# C1 整本缓存/导出取消：取消按钮不提前关卡，update 同时看 last_aborted
pt = read("panels/progress_toast")
assert 'text = "取消", bold = false, close_on_tap = false' in pt, "C1 取消按钮仍会提前关门"
assert "local aborted = last_aborted or (toast ~= nil and toast.aborted == true)" in pt, "C1 update 未读取 last_aborted"
assert "function M.abort()" in pt and "function M.aborted()" in pt, "C1 取消入口缺失"

# C3 地址保存失败保留面板与草稿
fp = read("panels/form_panel")
assert "if changed and opts.on_save and opts.on_save(draft) == false then return false end" in fp, "C3 FormPanel 保存失败仍关闭"
md = read("uikit/modal")
assert "if on_close then local ok_close, keep = Safe.safe(on_close); if ok_close and keep == false then closing = false; return end end" in md, "C3 Modal 不支持 on_close veto"
sv = read("menus/server")
assert 'on_save = function(d) if api.applyServerAddress(self, d.ip, d.port) == false then return false end self._server_draft = nil; return true end,' in sv, "C3 地址保存失败未返回 false"

# C4/E5 检查更新取消/关闭立即释放 40s 锁，旧回调按 attempt 作废
up = read("menus/update")
assert 'self._update_check_attempt = (self._update_check_attempt or 0) + 1' in up
assert 'local attempt, lock_key, cleanup_entry = self._update_check_attempt, nil, nil' in up
assert 'lock_key = Timer.after("menu.update.interactive_lock", 40, done, Timer.app_scope())' in up
assert 'if lock_key then Timer.cancel(lock_key); lock_key = nil end' in up, "C4/E5 未取消真实 lock key"
assert 'Timer.cancel("menu.update.interactive_lock")' not in up, "C4/E5 仍按裸 key 取消"
assert 'on_close = function() clear_box_ref(); done() end' in up, "检查更新关闭未释放锁"
assert 'callback = function() cancelled = true; done() end' in up, "取消按钮未立即释放锁"
assert 'if self._update_check_attempt ~= attempt then return end' in up, "旧检查回调未按 attempt 作废"

# E1 目录点章：真实 timer key、可取消、20ms 合帧
hc = read("host/catalog")
assert "function api.cancelCatalogJump(self)" in hc, "E1 缺少取消入口"
assert 'self._catalog_jump_timer_key = Timer.after(Timer.key_for(self, "catalog.jump_debounce"), 0.02, function()' in hc
assert "if self._catalog_jump_timer_key then return end" in hc, "E1 锁仍用布尔值"
assert "if not self._catalog_jump_timer_key then api.cancelCatalogJump(self) end" in hc, "E1 Timer.after 失败未清 pending"
assert 'api.cancelCatalogJump(self)\n        if self._catalog_view then' in hc, "E1 重开目录未取消旧点章"
assert "on_back = function(view)\n            api.cancelCatalogJump(self)" in hc, "E1 返回未取消点章"
assert "on_lifecycle_close = LC and function() api.cancelCatalogJump(self)" in hc, "E1 生命周期关闭未取消点章"

# E2 快捷面板 0.1s 后可点外部收起
rt = read("uikit/reader_toolbar")
assert 'Timer.after(Timer.key_for(self, "swallow_dismiss"), 0.1, function()' in rt, "E2 仍吞外部点击 0.6s"

# E3 弹窗按钮同步回调，无 180ms 定时器延迟
dc = read("uikit/dialog_card")
tap = dc[dc.index("function CardButton:onTap()"):dc.index("local Divider = Widget:extend")]
assert "BTN_PRESS_FEEDBACK_DELAY" not in tap and "Timer.fire(" not in tap, "E3 弹窗按钮仍有固定延迟"
assert tap.index("setPressed(true)") < tap.index("Safe.safe(cb)") < tap.index("host._button_pressed = false"), "E3 按钮顺序异常"

# E4 三处 2 秒冷却改为任务/弹窗生命周期锁
fh = read("feature/feature_home")
assert "_search_dialog_at" not in fh, "E4 首页搜书仍有 2 秒锁"
assert "if prev and UIManager:isWidgetShown(prev) then return end" in fh, "E4 搜书未按弹窗存活防重入"
assert "if self._search_dialog == d then self._search_dialog = nil end" in fh, "E4 搜书弹窗关闭未清引用"
hs = read("feature/home_sync")
assert "_sync_home_at" not in hs, "E4 首页同步仍有 2 秒冷却"
assert "syncProgressAsync(self, local_books, no_push, function(res)\n            finish_sync()" in hs, "E4 首页同步失败/完成未清 pending"
bs = read("book/bookshelf_view")
assert "_shelf_net_at" not in bs, "E4 书架冷缓存仍有 2 秒锁"
assert "if self._shelf_net_pending then Plog.dlog" in bs and "local function finish_shelf(ok_open)" in bs
assert "on_fail = function() finish_shelf(false) end" in bs, "E4 书架锁未覆盖探活失败"
assert "if not accepted then finish_shelf(false) end" in bs, "E4 书架锁未覆盖未受理"

# G1 首页心跳：保存真实 timer key、stop 真取消、失败退避 + markBackendDown
ht = read("home/home_ticker")
assert "self._home_timer_key = Timer.after(Timer.key_for(self, \"tick\"), delay, tick, hscope)" in ht
assert "if self._home_timer_key then Timer.cancel(self._home_timer_key); self._home_timer_key = nil end" in ht, "G1 stopHomeTicker 仍取消失败"
assert "local BACKOFF = {16, 30, 60, 120, 300}" in ht, "G1 缺少本地指数退避"
assert "markBackendDown(self, why)" in ht and "clearBackendDown(self)" in ht, "G1 探活失败未标记后端冷却"
assert "self._local_net_down and 8" not in ht and "or 25) or next_tick_delay" not in ht, "G1 仍有 8s/25s 永久空转"

# G2 占位补全：指数退避 + 检查预取任务存活 + 结束即停
oc = read("session/open_chapter")
assert "local FILL_DELAYS = {0.5, 1, 2, 4, 5}" in oc and "if tries > 16 then stop_watch" in oc, "G2 仍按 0.5s 轮询 120s"
assert "isSubProcessDone(task.pid, false)" in oc, "G2 未检查预取子进程存活"
assert 'stop_watch("no_task")' in oc and 'stop_watch(task.done and "task_done" or "task_exit")' in oc, "G2 任务结束未停止"
pf = read("session/prefetch")
assert "if timed_out_alive and task.pid then" in pf
assert "doOpen()\n                return false\n            end\n            clearTask()" in pf, "G2 超时存活误清 task 记录"

# G3 唤醒:未配置/关 Wi-Fi 不探;4 次退避
aslp = read("menus/autosleep")
assert "local RESUME_PROBE_MAX_ATTEMPTS = 4" in aslp
assert "math.min(8, 2 * (tonumber(attempt) or 1))" in aslp, "G3 重连未退避"
assert "if not plugin or plugin._health_ok == true then return false end" in aslp, "G3 已健康仍重复探活"
assert 'if tostring(backend.backendAddress(plugin) or ""):match("^%s*$") then return false end' in aslp, "G3 未配置地址仍探活"
assert "type(NetworkMgr.isWifiOn) == \"function\"" in aslp and "if ok_w and on == false then return false end" in aslp, "G3 Wi-Fi 关闭仍探活"
assert "if resume_should_probe(runtime.plugin) then Safe.safe(function() resume_reconnect(1) end) end" in aslp, "G3 onResume 未按条件探活"

# 语法校验：所有本轮触达文件
lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("home/home_ticker", "session/open_chapter", "session/prefetch", "menus/update",
            "menus/server", "menus/autosleep", "host/catalog", "book/bookshelf_view",
            "feature/feature_home", "feature/home_sync", "panels/progress_toast",
            "panels/form_panel", "uikit/modal", "uikit/reader_toolbar", "uikit/ui_common",
            "uikit/dialog_card"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(rel, root)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("day1_batch12=1")
PY
[ "$?" -eq 0 ] || fail "0.8.116 Batch1+2 契约未通过"

case_finish