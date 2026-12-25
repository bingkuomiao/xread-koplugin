#!/bin/bash
# TC-179 0.6.290→0.7.17 审查修复（0.7.18）
# P1：doc_switching 只有成功回调才清，showReader 在「文件不存在/格式不支持」两条路径
#     永不回调 → 标志永久为真（进度不落盘/缓存不清/跳章守卫卡死）。补 6.5s 代次兜底 +
#     回书架/回首页显式退出清零（不写在 onCloseDocument，避免换章中途放行）。
# P2：延迟 trim 用排期时读点；目录签名变化归零 _cache_idle；TapBox 去重收窄到同一
#     输入帧并升 warn；clean_url 只压 path 段。
# P3：Perf.phase 加 TTL；坏包校验失败关加载牌；EOCD 认「末尾合法记录」；
#     trimBook/trimGlobal 计数按真实删除数。
CASE_ID="179_audit_fixes"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-179 审查修复：P1 换文档兜底 / P2 边界 / P3 细节"

TMPLUA=$(mktemp /tmp/xread_audit_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
local K = os.getenv("KOREADER_DIR")
package.path = os.getenv("XREAD_LUA_PATH") .. "/?.lua;"
    .. K .. "/lib/koreader/common/?.lua;" .. K .. "/lib/koreader/?.lua;" .. package.path
package.cpath = K .. "/lib/koreader/?.so;" .. K .. "/lib/koreader/libs/?.so;" .. package.cpath

local function fail(msg) io.write("FAIL: " .. msg .. "\n"); os.exit(1) end
local function eq(a, b, msg)
    if a ~= b then fail(string.format("%s（实际 %s，期望 %s）", msg, tostring(a), tostring(b))) end
end
local function ok(cond, msg) if not cond then fail(msg) end end

package.loaded["logger"] = { warn = function() end, info = function() end, err = function() end, dbg = function() end }
package.loaded["ltn12"] = {}
package.loaded["xread.net.api"] = {}
package.loaded["xread.core.util"] = {}
package.loaded["xread.core.perf"] = {}
package.loaded["xread.core.json"] = { reason = "builtin" }

-- ① shared：会话字段登记 + clear_session 一并清掉 doc_switching_gen
package.loaded["xread.core.trace"] = { reset = function() end }
local SHARED = require("xread.core.shared")
ok(SHARED.tasks:get("doc_switching_gen") == nil, "shared 未登记 doc_switching_gen")
SHARED.tasks:set("open_flow", "doc_switching", true); SHARED.tasks:set("open_flow", "doc_switching_gen", 7)
SHARED.session:clear("test")
eq(SHARED.tasks:get("doc_switching"), nil, "clear_session 未清 doc_switching")
eq(SHARED.tasks:get("doc_switching_gen"), nil, "clear_session 未清 doc_switching_gen")

-- ② clean_url：path 段压 //，query 原样保留
local Client = require("xread.net.client")
eq(Client.clean_url("http://h:7777/#/reader3//getChapterList?accessToken=a//b&v=1"),
    "http://h:7777/reader3/getChapterList?accessToken=a//b&v=1",
    "clean_url 改坏了 query 里的 //")
eq(Client.clean_url("http://h:7777//reader3//x"), "http://h:7777/reader3/x",
    "clean_url 未压 path 段 //")
eq(Client.clean_url("https://h/base?u=http://x/y"), "https://h/base?u=http://x/y",
    "clean_url 改坏了 query 里的 URL")

-- ③ Idle.frame：每次 InputEvent 钩子 +1（TapBox 同帧去重依赖它）
local registered, clock = nil, 100
package.loaded["ui/uimanager"] = {
    getElapsedTimeSinceBoot = function() return clock end,
    event_hook = { register = function(_, name, fn) registered = fn end },
    scheduleIn = function() end, unschedule = function() end,
}
local Idle = require("xread.core.idle")
eq(Idle.frame(), 0, "初始帧号应为 0")
ok(type(registered) == "function", "InputEvent 钩子未注册")
registered(); eq(Idle.frame(), 1, "一次输入帧后帧号应为 1")
Idle.frame(); eq(Idle.frame(), 1, "未新输入时帧号不应增长")
registered(); eq(Idle.frame(), 2, "第二次输入帧后帧号应为 2")

-- ④ comic_cache：EOCD 必须认「末尾合法记录」；removePack 返回真实结果；计数按真实删除
local CC = require("xread.cache.comic_cache")
local lfs = require("libs/libkoreader-lfs")
local dir = os.getenv("XREAD_AUDIT_DIR")
local SIG = string.char(80, 75, 5, 6)
local function eocd(entries)
    local b = function(n) return string.char(n % 256, math.floor(n / 256) % 256) end
    return SIG .. b(0) .. b(0) .. b(entries) .. b(entries) .. string.rep("\0", 8) .. b(0)
end
local function writeFile(name, body)
    local p = dir .. "/" .. name
    local f = assert(io.open(p, "wb"))
    f:write(body)
    f:close()
    return p
end
-- 合法包：末尾合法 EOCD，条目 5
local p_ok = writeFile("ok.cbz", string.rep("x", 1100) .. eocd(5))
eq(CC.packOk(p_ok), true, "合法 EOCD 包应通过")
eq(CC.zipPages(p_ok), 5, "zipPages 应取到条目数 5")
-- 伪签名在前（条目 7，记录不结束于文件尾）+ 合法尾（条目 3）
local fake = SIG .. "abcdefghij" .. string.char(7, 0) .. "garbage"
local p_fake = writeFile("fake.cbz", string.rep("x", 1100) .. fake .. eocd(3))
eq(CC.packOk(p_fake), true, "带伪签名前缀的合法包仍应通过")
eq(CC.zipPages(p_fake), 3, "zipPages 应取末尾合法 EOCD 的 3 而不是伪签名的 7")
-- 只有伪签名、后面是垃圾（不是完整记录）
local p_bad = writeFile("bad.cbz", string.rep("x", 1100) .. fake .. "trailing")
eq(CC.packOk(p_bad), false, "只有伪签名的坏包不应通过")
-- 条目数为 0 的合法 EOCD 也不算完整包
local p_zero = writeFile("zero.cbz", string.rep("x", 1100) .. eocd(0))
eq(CC.packOk(p_zero), false, "条目数 0 不应算完整包")
-- removePack 返回值
ok(CC.removePack(p_ok) == true and lfs.attributes(p_ok) == nil, "removePack 成功应返回 true 并删文件")
ok(CC.removePack(p_ok) == false, "removePack 文件不存在应返回 false")
-- trimGlobal 计数按真实删除数：失败的项（非空目录冒充 .cbz）不能算已删
local tdir = dir .. "/trim"
lfs.mkdir(tdir)
lfs.mkdir(tdir .. "/zombie.cbz")
writeFile("trim/zombie.cbz/child", "x")
local p_old = writeFile("trim/old.cbz", string.rep("y", 1200))
local d, _ = CC.trimGlobal(tdir, 0, {})
eq(d, 1, "trimGlobal 删除计数应只算真实删掉的 1 个")
ok(lfs.attributes(p_old) == nil, "old.cbz 应已删除")
ok(lfs.attributes(tdir .. "/zombie.cbz", "mode") == "directory", "删失败的目录应保留")

io.write("OK\n")
LUA

TMPDIR_TEST=$(mktemp -d /tmp/xread_audit_XXXX)
out=$(cd "$KOREADER_DIR" && KOREADER_DIR="$KOREADER_DIR" XREAD_LUA_PATH="$PLUGIN_SRC" XREAD_AUDIT_DIR="$TMPDIR_TEST" ./lib/koreader/luajit "$TMPLUA" 2>&1)
rc=$?
rm -f "$TMPLUA"
rm -rf "$TMPDIR_TEST"
if [ "$rc" -ne 0 ] || [ "$out" != "OK" ]; then
    fail "审查修复单测失败：$(echo "$out" | tail -6)"
fi
log "  shared / clean_url / Idle.frame / EOCD / removePack 计数 PASS"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

def check(cond, msg):
    if not cond:
        print('FAIL: ' + msg)
        sys.exit(1)

# ---------- P1：doc_switching 兜底 + 显式退出清零 ----------
fh = read('feature/feature_open_html')
check('SHARED.tasks:set("open_flow", "doc_switching_gen", (SHARED.tasks:get("doc_switching_gen") or 0) + 1)' in fh,
      'M.open 未递增 doc_switching_gen')
check('local switch_gen = SHARED.tasks:get("doc_switching_gen")' in fh, '未捕获本次 switch_gen')
i_timer = fh.index('Timer.fire("open_html", 6.5, function()')
tail = fh[i_timer:fh.index('end)', i_timer)]
check('if SHARED.tasks:get("doc_switching_gen") == switch_gen and SHARED.tasks:get("doc_switching") then' in tail,
      '6.5s 兜底未按代次清 doc_switching')
check('Plog.dlogw("doc_switch", "timeout clear gen=%d", switch_gen)' in tail,
      '超时清 doc_switching 未留痕')
check('SHARED.tasks:set("open_flow", "doc_switching", nil)' in tail, '超时未清 doc_switching')

cl = read('quick/close')
check('local function _clearDocSwitching(reason)' in cl, 'close 缺少显式退出清零助手')
cs_i = cl.index('api.closeBookToShelf = function(self)')
home_i = cl.index('api.closeBookToHome = function(self, direct)')
cs = cl[cs_i:home_i]
check('_clearDocSwitching("shelf")' in cs, 'closeBookToShelf 未清 doc_switching')
check(cs.index('_clearDocSwitching("shelf")') < cs.index('api._commitReadProgress(self)'),
      'closeBookToShelf 清零必须早于进度提交')
home = cl[home_i:]
check('_clearDocSwitching("home")' in home, 'closeBookToHome 未清 doc_switching')
check(home.index('_clearDocSwitching("home")') < home.index('api._commitReadProgress(self)'),
      'closeBookToHome 清零必须早于进度提交')
# 不能在 onCloseDocument 顶部无条件清（switchDocument 换章也会走 onCloseDocument）
oc = cl[cl.index('function XRead:onCloseDocument()'):cs_i]
check('_clearDocSwitching' not in oc, 'onCloseDocument 里不能无条件清 doc_switching（换章会误放行）')

sh = read('core/shared')
check('"doc_switching", "doc_switching_gen"' in sh, 'shared FIELDS.tasks 未登记 doc_switching/doc_switching_gen')
check('tasks:clear_session()' in sh, 'session:clear 未联动清除任务字段')

# ---------- P2 ----------
co = read('feature/cache/comic_open')
check('local reading = C.reading_fixed and tonumber(C.reading) or tonumber(P.SHARED.session:get("index"))' in co,
      '延迟 trim 未优先用排期时捕获的读点')
check('local reading_at = reading' in co and 'reading = reading_at, reading_fixed = true' in co,
      '延迟闭包未捕获读点')
i_bad = co.index('if not ComicCache.packOk(path) then\n                Plog.dlogw("comic_open", "bad_pack')
bad = co[i_bad:i_bad + 900]
check('ComicPlate.close("pack_failed")' in bad, '坏包校验失败未关闭加载牌')

cv = read('book/catalog_view')
i_sig = cv.index('if sig ~= self._cache_sig then')
seg = cv[i_sig:cv.index('self:_scheduleCacheTick()', i_sig)]
check('self._cache_idle = 0' in seg, '目录签名变化未归零 _cache_idle')

up = read('uikit/ui_primitives')
check('Idle.frame() ~= LAST_TAP.frame' in up, 'TapBox 去重未收窄到同一输入帧')
check('logger.warn("xread tap_cross blocked"' in up, 'TapBox 吞点击未升到 warn')
il = read('core/idle')
check('function M.frame()' in il and 'frame_no = frame_no + 1' in il,
      'Idle 未提供按输入帧递增的帧号')

cn = read('net/client')
check('local q = u:find("?", 1, true)' in cn, 'clean_url 未按 query 分段')
check('u:sub(1, q - 1):gsub("([^:])//+", "%1/")' in cn, 'clean_url 仍对整串压 //')

# ---------- P3 ----------
pf = read('core/perf')
check('local PHASE_TTL = 5' in pf and 'M.current_at' in pf, 'Perf.phase 无过期标记')
check('phase_now()' in pf, 'stall 行未使用带 TTL 的 phase')
check('M.current_at = now()' in pf.split('function M.phase(name)', 1)[1],
      'Perf.phase 未刷新时间戳')

cc = read('cache/comic_cache')
check('local function eocd_entries(data)' in cc, 'EOCD 未改为末尾合法记录校验')
check('if found + 22 + clen - 1 == #data then' in cc, 'EOCD 校验未检查记录结束于文件尾')
check('return ok and removed and true or false' in cc, 'removePack 未返回真实删除结果')
check('#drop' not in cc, 'trimBook/trimGlobal 仍按计划数返回删除数')
check(cc.count('if M.removePack(it.path) then n_rm = n_rm + 1 end') == 2,
      'trimBook/trimGlobal 都应按真实删除计数')

doc = (root.parent / 'doc/漫画缓存改造方案.md').read_text(encoding='utf-8')
check('`<=0` 表示不限额' not in doc, '文档仍写 limit_bytes 的 <=0 表示不限额')
check('`0`/负数 = 零额度' in doc, '文档未更正 limit_bytes 语义')

print('OK')
PY
[ $? -eq 0 ] || fail "静态契约检查失败"

log "  P1 兜底/退出清零 + P2/P3 静态契约 PASS"
case_finish
