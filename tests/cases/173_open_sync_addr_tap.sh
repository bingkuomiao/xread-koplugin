#!/bin/bash
# TC-173 开书进度优先级 / 后端地址归一化 / 点击穿透护栏（0.7.13）
# 背景（真机 12-14 两份 diag）：
#   ① 点封面打开《妖神记》第 354 话（内部 592），实际打开第 32 话：sync_open 只要
#      cloud ~= start 就无条件覆盖，云端停在旧设备留下的 32。
#   ② 地址被填成 http://127.0.0.0:7777（应为 127.0.0.1），且地址栏允许粘贴
#      http://host:7777/#/ —— #/ 是前端路由，拼接口后 # 之后整段被当 fragment 丢掉。
#   ③ 22:51:41 同一秒出现 more_row 与 open_book：卡顿后积压的点击成串派发，
#      一次手势打中两个控件（点「更多」却进了书）。
#   ④ 每条网络错误被写两遍（logger.warn 与 [ERR] sink 同写一个文件）+ 10 行栈。
# 断言：进度只在云端更靠后时接管、显式目标章不被顶掉；地址拆解/校验/清洗生效且
#       保留 query；跨控件点击去重存在；[ERR] 不再双写、网络错误不打栈。
CASE_ID="173_open_sync_addr_tap"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-173 开书进度优先级 / 地址归一化 / 点击穿透"

TMPLUA=$(mktemp /tmp/xread_err_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
local K = os.getenv("KOREADER_DIR")
package.path = os.getenv("XREAD_LUA_PATH") .. "/?.lua;"
    .. K .. "/lib/koreader/common/?.lua;" .. K .. "/lib/koreader/?.lua;" .. package.path
package.cpath = K .. "/lib/koreader/?.so;" .. K .. "/lib/koreader/libs/?.so;" .. package.cpath

local out = {}
local function record(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[i] = tostring(select(i, ...)) end
    out[#out + 1] = table.concat(parts, " ")
end
package.loaded["logger"] = { warn = record, info = record, err = record, dbg = record }
package.loaded["xread.core.trace"] = { open_trace = "-" }

local Err = require("xread.core.err")
local function fail(msg) io.write("FAIL: " .. msg .. "\n"); os.exit(1) end
local function run(fn)
    out = {}
    fn()
    return out
end
local function joined(lines) return table.concat(lines, "\n") end
local function count(lines, needle)
    local n = 0
    for _, l in ipairs(lines) do if l:find(needle, 1, true) then n = n + 1 end end
    return n
end

-- ① 网络类失败：只留一行现场，不打栈（栈每次一样，纯噪音）
local net = "HTTP GET 失败: 网络错误 nil @http://192.168.31.65:7777/reader3/getChapterList"
local l1 = run(function() Err.report("net", "client.guard", "EN0001", {}, net) end)
if #l1 ~= 1 then fail("网络错误应只写 1 行（实际 " .. #l1 .. " 行）") end
if not joined(l1):find("网络错误", 1, true) then fail("网络错误首行丢了原文") end
if count(l1, "stack traceback") > 0 then fail("网络错误不该打栈") end

-- ② 同一错误 20s 内重复：折叠成 [ERRDUP]，不再刷现场
local l2 = run(function() Err.report("net", "client.guard", "EN0002", {}, net) end)
if not joined(l2):find("ERRDUP", 1, true) then fail("重复错误未折叠成 ERRDUP") end

-- ③ 交替出现两种错误：旧实现单槽 last_sig 会互相顶掉，两边都不折叠
local a, b = "boom-a", "boom-b"
run(function() Err.report("ui", "t.alt", "EU0001", {}, a) end)
run(function() Err.report("ui", "t.alt", "EU0002", {}, b) end)
local l3 = run(function() Err.report("ui", "t.alt", "EU0003", {}, a) end)
if not joined(l3):find("ERRDUP", 1, true) then
    fail("A/B/A 交替时第三次未折叠（单槽去重回归）")
end

-- ④ 非网络错误仍要留栈（排查靠它）
local l4 = run(function() Err.report("ui", "t.trace", "EU0004", {}, "attempt to index a nil value") end)
if count(l4, "stack traceback") == 0 then fail("非网络错误被误删了 traceback") end

io.write("OK\n")
LUA

out=$(cd "$KOREADER_DIR" && KOREADER_DIR="$KOREADER_DIR" XREAD_LUA_PATH="$PLUGIN_SRC" ./lib/koreader/luajit "$TMPLUA" 2>&1)
rc=$?
rm -f "$TMPLUA"
if [ "$rc" -ne 0 ] || [ "$out" != "OK" ]; then
    fail "错误日志去重单测失败：$(echo "$out" | tail -8)"
fi
log "  错误日志：网络不打栈 / 重复折叠 / 交替去重 / 非网络留栈 PASS"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path

root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

def check(cond, msg):
    if not cond:
        print('FAIL: ' + msg)
        sys.exit(1)

# ---------- ① 开书进度优先级 ----------
ob = read('xread/session/open_book.lua')
check('api.openBook = function(self, book, opts)' in ob, 'openBook 未接受 opts（显式目标章）')
check('local explicit = tonumber(opts and opts.index)' in ob, 'openBook 未解析显式 index')
check('local start = explicit or ((tonumber(book.durChapterIndex) or 0) + 1)' in ob,
      '起始章未优先取显式 index')
check('local newer = cloud ~= nil and cloud > start' in ob,
      '云端进度未改判「更靠后才接管」')
check('cloud ~= nil and cloud ~= start' not in ob,
      '仍在按 cloud ~= start 无条件覆盖（0.7.13 已修，勿回退）')
check('if cloud and cloud ~= start then' not in ob, '旧的覆盖分支又回来了')
check('if SHARED.services.book_settings.syncOnOpenEnabled(self) and not explicit then' in ob,
      '显式指定章节时仍去拉云端进度')
check('skip reason=explicit' in ob, '显式开书缺少跳过日志')
check('SHARED.services.prefetch._prefetchCurrentContent(self, book, chapters, start, true)' in ob,
      '开书首章预取未按 force 立即起跑（0.7.24 P0-a：sync_on_open 不再挡预取）')
check('explicit ~= nil)' not in ob,
      '旧的 explicit ~= nil 预取判断又回来了（会触发 skip reason=sync_on_open）')
check('SHARED.cancelPrefetchCurrent(book, _old_start, "cloud_newer")' in ob,
      '云端改章后未取消旧目标章的在途预取（0.7.24 P0-a）')

# ---------- ② 后端地址归一化 ----------
cl = read('xread/net/client.lua')
check('local function clean_url(url)' in cl, 'client 缺少 clean_url 收口')
check('u = u:gsub("#/+", "/"):gsub("#", "")' in cl, 'clean_url 未把 #/ 折成 /')
check('[#?].*$' not in cl, 'clean_url 误删 query（accessToken 挂在 query 上）')
# 0.7.18：重复斜杠只压 path 段，query 原样保留
check('local q = u:find("?", 1, true)' in cl and 'u:sub(1, q - 1):gsub("([^:])//+", "%1/")' in cl,
      'clean_url 仍对整串压 //（会改坏 query 参数）')
ch = read('xread/net/client_http.lua')
check('url = self.clean_url(url)' in ch, '_request 未调用 clean_url')
check('Client.clean_url = clean_url' in cl, 'clean_url 未导出（单测/排障要用）')

sv = read('xread/menus/server.lua')
check('local function split_address(addr)' in sv, 'server 缺少 split_address')
check('s = s:gsub("#.*$", "")' in sv, 'split_address 未去掉 #/ 前端路由')
check('if own_port ~= "" then p = own_port end' in sv, '链接自带端口未优先于端口框')
check('if host == "127.0.0.0" then' in sv, '未拦截 127.0.0.0（真机事故地址）')
check('只填 IP 或域名' in sv, '地址校验缺少给用户看的正确写法提示')
check('scheme = (scheme and scheme:lower() == "https") and "https" or "http"' in sv,
      '粘贴 https 链接会被降级成 http')

bk = read('xread/net/backend.lua')
check('function api.backendAddress(self)' in bk and 's = s:gsub("#.*$", ""):gsub("/+$", "")' in bk,
      'backendAddress 未做最小归一化')
check('s = s:gsub("#.*$", "")                    -- 0.7.13' in bk,
      'display_address 仍会把 #/ 显示给用户')

dg = read('xread/core/diag.lua')
check('http://192.168.31.65:7777' in dg, '诊断上传兜底地址未跟进当前后端')

# ---------- ③ 点击穿透护栏 ----------
up = read('xread/uikit/ui_primitives.lua')
check('local function cross_tap_blocked(gx, gy, now)' in up, '缺少跨控件点击去重')
check('local CROSS_TAP_WINDOW = 0.15' in up, '跨控件去重窗口不是 0.15s')
check('if Idle.frame() ~= LAST_TAP.frame then return false end' in up,
      '去重未收窄到同一输入帧（快设备/自动化正常连点会被误吞）')
check('LAST_TAP.at, LAST_TAP.x, LAST_TAP.y, LAST_TAP.frame = now, gx, gy, Idle.frame()' in up,
      '没有记录本次点击所在输入帧')
check('if cross_tap_blocked(gx, gy, now) then' in up, 'TapBox:onTapSelect 未接去重')
# 0.7.18：吞输入升到 warn + xread 前缀，用户诊断日志里能直接 grep
check('logger.warn("xread tap_cross blocked"' in up, '穿透被吞时没有可落盘的留痕（应为 warn）')
check(up.index('cross_tap_blocked(gx, gy, now)') < up.index('self._tap_block_until = now + window'),
      '去重必须早于单控件 debounce')

# ---------- ④ [ERR] 不双写 ----------
sl = read('xread/core/settings_log.lua')
check('log_tap.last_write = { body = tostring(body or text), at = os.time() }' in sl,
      'log_append 未记录刚写入的正文（无法判双写）')
check('and tostring(last.body or ""):find(body, 1, true) then' in sl,
      '[ERR] sink 未跳过 logger 已写过的同一段正文')
check('log_append(string.format("%s [%s] %s",\n                            os.date("[%m-%d %H:%M:%S]"), kind, body), body)' in sl,
      'logger 通道未把正文交给 log_append（去重键缺失）')

er = read('xread/core/err.lua')
check('local function is_net_failure(text)' in er, '缺少网络类失败判定')
check('local function dup_count_of(sig, now)' in er, '去重仍是单槽（应改成 sig 小表）')
check('local last_sig, last_at, dup_count' not in er, '旧单槽去重残留')
check('if is_net_failure(err) then return id end' in er, '网络失败仍在打栈')

print('static=ok')
PY
[ $? -eq 0 ] || fail "静态契约检查失败"
log "  静态契约：开书优先级 / 地址归一化 / 穿透护栏 / 日志去重 PASS"

case_finish
