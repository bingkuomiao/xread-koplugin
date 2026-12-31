#!/bin/bash
# TC-174 顶部连接状态及时更新 / 漫画加载牌文案随云端接管（0.7.14）
# 背景（真机 12-15 00:09 diag + 截图）：
#   ① 后端已恢复，首页顶栏仍挂「已断开」，进书后才变「已连接」。原因三处：
#      · 首页心跳固定 4 分钟才探活一次；
#      · 地址保存只弹提示卡，从不写连接状态通道；
#      · 结论只在弹失败卡的路径上产生，quiet 路径/探活通过都不纠正顶部。
#   ② 漫画点开时加载牌按「本地旧话名」上屏，随后 sync_open 因云端更靠后改了起话，
#      牌名与实际读的话不一致（牌写第 354 话 1，实际读云端更新的那一话）。
# 断言：setConnecting 让「已断开」退回未知（后台操作能重新显示）；连接状态只有一个
#       写入口且被探活/地址保存/心跳共用；断线期心跳每轮探活；加载牌能改标题且开书
#       在云端接管后立刻重命名。
CASE_ID="174_conn_status_plate"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-174 连接状态及时更新 / 加载牌文案同步"

TMPLUA=$(mktemp /tmp/xread_status_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
local K = os.getenv("KOREADER_DIR")
package.path = os.getenv("XREAD_LUA_PATH") .. "/?.lua;"
    .. K .. "/lib/koreader/common/?.lua;" .. K .. "/lib/koreader/?.lua;" .. package.path
package.cpath = K .. "/lib/koreader/?.so;" .. K .. "/lib/koreader/libs/?.so;" .. package.cpath

local seen = {}
local function note(text) seen[#seen + 1] = tostring(text) end

package.loaded["gettext"] = setmetatable({}, {
    __call = function(_, s) return s end,
})
package.loaded["ui/uimanager"] = {
    unschedule = function() end,
    -- clear() 走 UIManager:scheduleIn(remain, fn)：冒号调用把 self 塞到第一个参数，
    -- 桩要按「最后一个参数是函数」取，直接执行（等价于最短展示时长已到）。
    scheduleIn = function(_, a, b)
        local fn = type(b) == "function" and b or (type(a) == "function" and a or nil)
        if fn then fn() end
    end,
}
package.loaded["logger"] = { warn = function() end, info = function() end, dbg = function() end }
package.loaded["device"] = {
    hasKeys = function() return false end,
    hasBattery = function() return false end,
    hasFrontlight = function() return false end,
}
package.loaded["xread.home.home_view"] = {
    -- 生产实现是 HomeView.update_header(self, opts)：Safe.safe 不传 self，
    -- 所以这层桩要兼容「(opts)」与「(self, opts)」两种调用形态。
    update_header = function(a, b) note((b or a) and (b or a).sync_text) end,
}
package.loaded["xread.core.shared"] = { runtime = { get = function(_, k) return nil end, set = function() end } }

local AS = require("xread.core.activity_status")
-- 0.8.3 架构收敛：core 不再反向 require home，由首页层把顶栏更新回调注册给状态通道。
AS.set_home_updater(package.loaded["xread.home.home_view"].update_header)
local function fail(msg) io.write("FAIL: " .. msg .. "\n"); os.exit(1) end

-- ① 断网时：操作态必须让位给「已断开」
AS.setBase(AS.statusText(false), false)
AS.set("下载中")
if seen[#seen] ~= "已断开" then fail("断网时后台操作态压过了已断开: " .. tostring(seen[#seen])) end

-- ② 地址改好、探活还没结论：必须回到「连接中」，且不再拿旧的 false 压住操作态
AS.clear()
AS.setConnecting()
if seen[#seen] ~= "连接中" then fail("setConnecting 未把顶部改成连接中") end
AS.set("缓存中")
if seen[#seen] ~= "缓存中" then
    fail("连接中状态下后台操作仍被压住（不联通标志没回到未知）: " .. tostring(seen[#seen]))
end

-- ③ 探活通过：立刻回落「已连接」，不留在操作态
AS.clear()
AS.setBase(AS.statusText(true), true)
if seen[#seen] ~= "已连接" then fail("探活通过后顶部未变已连接") end

-- ④ 重复设同一状态不重复推送（e-ink 防止无谓刷屏）
local n = #seen
AS.setBase(AS.statusText(true), true)
if #seen ~= n then fail("同一连接状态重复推送（会白刷一帧）") end

io.write("OK\n")
LUA

out=$(cd "$KOREADER_DIR" && KOREADER_DIR="$KOREADER_DIR" XREAD_LUA_PATH="$PLUGIN_SRC" ./lib/koreader/luajit "$TMPLUA" 2>&1)
rc=$?
rm -f "$TMPLUA"
if [ "$rc" -ne 0 ] || [ "$out" != "OK" ]; then
    fail "连接状态通道单测失败：$(echo "$out" | tail -8)"
fi
log "  状态通道：断开优先 / 连接中放开 / 瞬间纠正 / 不重复推送 PASS"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path

root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

def check(cond, msg):
    if not cond:
        print('FAIL: ' + msg)
        sys.exit(1)

# ---------- ① 连接状态：唯一写入口 ----------
asf = read('core/activity_status')
check('function M.setConnecting()' in asf, '状态通道缺少「连接中」入口')
check('base, network_ready = text, nil' in asf, 'setConnecting 未把联通标志置回未知')

bk = read('net/backend')
check('function api.pushConnStatus(self, ready, text)' in bk, 'backend 缺少 pushConnStatus 唯一写入口')
check('self._health_ok = ready and true or false' in bk, 'pushConnStatus 未同步首页重建用的 _health_ok')
check('ActivityStatus.setBase(ActivityStatus.statusText(ready), ready)' in bk,
      'pushConnStatus 未走统一文案出口')
check('api.pushConnStatus(self, false)' in bk, '失败结论未纠正顶部')
check('api.pushConnStatus(self, true)' in bk, '探活通过未纠正顶部')
check(bk.index('api.pushConnStatus(self, false)') < bk.index('if type(opts.on_fail)'),
      'quiet 失败路径仍未纠正顶部')

ht = read('home/home_ticker')
check('if rounds % 4 == 1 or self._health_ok ~= true then' in ht,
      '首页心跳仍是固定 4 分钟一轮（断线恢复要等 4 分钟）')
check('local delay = (self._health_ok == false) and fail_delay() or next_tick_delay()' in ht
      and 'local BACKOFF = {16, 30, 60, 120, 300}' in ht,
      '断线期间心跳未走指数退避（16/30/60/120/300s）')

# 地址/账号改完：主动探活 + 关页补推，不等定时心跳
check('function api.refreshConnStatus(self, reason, on_done, keep_connecting)' in bk, 'backend 缺少 refreshConnStatus')
check('self._conn_pending = seq' in bk, 'refreshConnStatus 未记录在飞探活（关页会重复探）')
check('if self._conn_seq ~= seq then return end' in bk, '过期探活结论未丢弃（旧地址会盖住新结论）')
check('api.pushConnStatus(self, nil)' in bk, 'refreshConnStatus 未先亮「连接中」')
check('elseif not keep_connecting then' in bk, 'refreshConnStatus 未支持早次失败保持连接中')
check('api.pushConnStatus(self, false, local_off_text())' in bk, '本机网络不可达未落到「未联网」文案')
check('function api.flushConnStatus(self, reason)' in bk, 'backend 缺少 flushConnStatus')
check('if self._health_ok ~= true and not self._conn_pending then' in bk,
      '关页补推时未顺手真探一次（仍是等定时检测）')

acct = read('menus/account')
check('Shared.services.backend.flushConnStatus(self, "account_page")' in acct, '账号页关闭未补推顶栏状态')
check('self._auth_invalid = true' in bk and 'api.pushConnStatus(self, false, _("未登录"))' in bk,
      '登录失败未标记认证失效并显示未登录')
check('strip_error_prefix' in bk and 'local function strip_error_prefix' in bk,
      '登录失败详情缺少前缀清洗函数定义')
check(bk.index('api.pushConnStatus(self, true)') < bk.index('Timer.fire("net", 0.35'),
      '登录成功未立刻写「已连接」（要等书架回填才变）')

st = read('menus/settings')
check('SHARED.services.backend.flushConnStatus(self, "settings_page")' in st, '设置页关闭未补推顶栏状态')

sv = read('menus/server')
check('SHARED.services.backend.refreshConnStatus(self, "server_save", function(ok, reason)' in sv,
      '地址保存未走统一探活入口')
check('SHARED.services.backend.flushConnStatus(self, "server_page")' in sv, '地址页关闭未补推顶栏状态')
check('BackendProbe.check' not in sv, '地址页仍自带一条探活路径（与统一入口重复）')

mn = read('main')
check('ActivityStatus = ActivityStatus,' in mn, 'main 未把 ActivityStatus 注入 backend')
# 0.7.14 真机踩过：注入写进 mount_features 而不是 mount_core，backend 是 CORE_SPECS，
# 缺键直接装配失败——插件整个不加载，模拟器停在 FileManager（24 超时才暴露）。
check(mn.index('mount_core{') < mn.index('ActivityStatus = ActivityStatus,')
      < mn.index('mount_features{'),
      'ActivityStatus 注入位置不在 mount_core（backend 是 CORE_SPECS，会装配失败）')
tst = read('menus/test')
check('Shared.services.backend.testConnection(self' in tst and 'api.pushConnStatus(self, false)' in bk, '测试连接失败未纠正顶部')

ph = read('core/plugin_host')
check('"ActivityStatus"' in ph,
      'backend 的依赖声明未包含 ActivityStatus')

# ---------- ② 加载牌：标题能改、开书会改 ----------
cp = read('reader/comic_plate')
check('function M.set_title(text)' in cp, '加载牌缺少 set_title')
check('live.title_text = s' in cp and 'live.title:setText(s)' in cp, 'set_title 未换标题文字')
check('live.ch_h = ts.h + ((live.sub_text or "") ~= "" and (live.gap + ss.h) or 0)' in cp,
      'set_title 未按新字重算整块高度（会按旧高度排版）')

ob = read('session/open_book')
check('local plate_wanted = isComic(book) and not cached_first' in ob,
      '开书未记住这一屏牌是否需要延迟上屏')
check('Timer.after(Timer.key_for(self, "open_book.slow_plate"), OPEN_FEEDBACK_DELAY' in ob,
      '开书加载牌未改为超时才显示（正常开书不弹窗）')
check('if plate_shown then' in ob and 'ComicPlate.set_title' in ob,
      '云端接管起话后未重命名加载牌')
check(ob.index('local newer = cloud ~= nil and cloud > start') < ob.index('ComicPlate.set_title'),
      '加载牌重命名早于「云端更靠后」判定（会在不接管时也改名）')
check('retitle index=%d cloud=%d' in ob, '重命名缺少诊断日志（复盘看不到）')

print('static=ok')
PY
[ $? -eq 0 ] || fail "静态契约检查失败"
log "  静态契约：单一状态入口 / 心跳补探 / 地址保存回写 / 牌名随云同步 PASS"

case_finish
