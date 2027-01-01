#!/bin/bash
# TC-373 0.8.153 开书等待反馈延迟：正常打开不弹窗，超过 2s 或异常才提示
# 需求：小说/漫画打开正常路径不弹加载牌/等待卡/登录等待框；仅当打开耗时超过
#   OPEN_FEEDBACK_DELAY（2s）仍停留在加载中才显示；失败/登录失败等异常仍即时提示。
# 契约：① open_book 的漫画加载牌、小说 ProgressToast、登录等待 MessageBox 均由 Timer 延迟；
#       ② comic_open 的加载牌与「正在取」toast 延迟，牌在时不叠 toast；
#       ③ open_chapter 小说切章等待卡延迟 2s（正常切章不闪卡）。
CASE_ID="373_08153_open_feedback_deferred"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-373 0.8.153 开书等待反馈延迟"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os
from pathlib import Path
import xread_contract as C
plugin = Path(os.environ["PLUGIN_SRC"])
ob = C.read_text("session/open_book", plugin)
co = C.read_text("feature/cache/comic_open", plugin)
oc = C.read_text("session/open_chapter", plugin)

# open_book：三个等待 UI 全部延迟到 2s 后，且终态/取消会清掉延迟定时器
assert "local OPEN_FEEDBACK_DELAY = 2" in ob, "open_book 缺少开书反馈延迟阈值 2s"
assert 'Timer.after(Timer.key_for(self, "open_book.slow_plate"), OPEN_FEEDBACK_DELAY' in ob, \
    "漫画开书加载牌仍在点下即弹"
assert 'Timer.after(Timer.key_for(self, "open_book.slow_toast"), OPEN_FEEDBACK_DELAY' in ob, \
    "小说开书 ProgressToast 仍在点下即弹"
assert 'if not cached_first and not isComic(book) then' in ob, \
    "漫画开书不应同时叠小说 ProgressToast"
assert 'if not cached_first and not isComic(book) then' in ob
seg_login = ob[ob.index("local login_prompt = { box = nil, cancelled = false, handle = {} }"):]
seg_login = seg_login[:seg_login.index("if SHARED.services.book_settings.syncOnOpenEnabled")]
assert "local login_slow_key = Timer.key_for(self, \"open_book.slow_login\")" in seg_login, \
    "登录等待框缺少延迟定时器键"
assert "Timer.after(login_slow_key, OPEN_FEEDBACK_DELAY" in seg_login, \
    "登录等待框仍在开书时立即弹出"
assert seg_login.index("Timer.after(login_slow_key, OPEN_FEEDBACK_DELAY") \
    < seg_login.index("login_prompt.box = MessageBox.show{"), \
    "登录等待 MessageBox 仍在延迟定时器之前创建"
for fn in ("api._cancelOpenBook", "api._finishOpenAttempt"):
    seg = ob[ob.index(fn + " = function(self)"):]
    assert seg.index("cancelSlowFeedback(self)") < 500, fn + " 未清理开书延迟反馈定时器"
assert "open_book.slow_plate" in ob and "open_book.slow_toast" in ob and "open_book.slow_login" in ob
assert "open_book.slow_plate" in ob.split("local function cancelSlowFeedback(plugin)", 1)[1][:800]

# comic_open：加载牌/「正在取」toast 延迟；异常提示仍即时
assert "local OPEN_FEEDBACK_DELAY = 2" in co, "comic_open 缺少开书反馈延迟阈值"
plate_timer = co.index('Timer.after(Timer.key_for(self, "comic_open.slow_plate"), OPEN_FEEDBACK_DELAY')
assert plate_timer > 0, "漫画加载牌仍在下载前立即上屏"
assert co.index("ComicPlate.show{") > plate_timer, "ComicPlate.show 必须位于延迟定时器回调内"
wt = co[co.index("local function waitToast()"):]
wt = wt[:wt.index("local function drop_stale", wt.index("local function waitToast()"))]
assert wt.index("Timer.after(Timer.key_for(self, \"comic_open.wait_toast\"), OPEN_FEEDBACK_DELAY") \
    < wt.index("MessageBox.toast"), "正在取 toast 仍在下载启动时立即弹出"
assert "toast_skip plate=1" in wt, "加载牌在时跳过 toast 的保护丢了"
assert 'Timer.cancel(Timer.key_for(self, "comic_open.slow_plate"))' in co, "开书完成/取消未清理慢反馈牌定时器"
assert 'Timer.cancel(Timer.key_for(self, "comic_open.wait_toast"))' in co, "开书完成/取消未清理慢反馈 toast 定时器"

# open_chapter：小说切章等待卡延迟到 2s，正常缓存切章不闪卡
assert "local toast_delay = 2.0" in oc, "切章等待卡仍会在 150ms 后闪出"
assert 'Timer.after(Timer.key_for(self, "open_chapter.switch_toast"), toast_delay' in oc
print("08153_open_feedback_deferred_static=PASS")
PY
[ "$?" -eq 0 ] || fail "0.8.153 开书等待反馈延迟静态契约未通过"

export XREAD_OPEN_BOOK_LUA="$(xread_src session/open_book)"
export XREAD_COMIC_OPEN_LUA="$(xread_src feature/cache/comic_open)"
TMPLUA=$(mktemp /tmp/xread_373_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
local function fail(msg) io.write("FAIL: " .. msg .. "\n"); os.exit(1) end
local function eq(a, b, msg)
    if a ~= b then fail(string.format("%s（实际 %s，期望 %s）", msg, tostring(a), tostring(b))) end
end
local function read(path)
    local f = assert(io.open(path, "rb")); local s = f:read("*a"); f:close(); return s
end
local function template(fmt, ...)
    local args = { ... }
    return (tostring(fmt):gsub("%%(%d+)", function(k) return tostring(args[tonumber(k)]) end))
end

-- ① 从生产 open_book.lua 抽取「加载牌 + 小说 ProgressToast」块，验证正常开书不立即弹窗、2s 后才提示。
local ob_src = read(os.getenv("XREAD_OPEN_BOOK_LUA"))
local s1 = ob_src:find("local plate_wanted = isComic(book) and not cached_first", 1, true)
local e1 = ob_src:find('Plog.dlog("open_book", "begin name=', s1, true)
assert(s1 and e1, "open_book.lua 未找到开书反馈块")
local block = ob_src:sub(s1, e1 - 1)

local function run_open_block(cached_first, comic)
    local timers = {}
    local counts = { plate = 0, toast = 0 }
    local env = setmetatable({
        book = { name = "测试书", bookUrl = "book://test" },
        chapters = { { title = "第1话 测试", url = "ch://1" } },
        start = 1, cached_first = cached_first, isComic = function() return comic end,
        comicPackLocal = function() return false end,
        self = { _open_generation = 7, _opening_book = true, _opening_book_key = "book://test",
            chapter_cache = { get = function() return nil end } },
        open_gen = 7, incoming_key = "book://test", scope = {},
        L = { alive = function() return true end },
        OPEN_FEEDBACK_DELAY = 2,
        Timer = {
            key_for = function(_, key) return "k:" .. tostring(key) end,
            after = function(key, delay, fn, scope) timers[#timers + 1] = { key = key, delay = delay, fn = fn, scope = scope } end,
        },
        guard = function(fn, ...) return fn(...) end,
        Plog = { dlog = function() end },
        Autotest = { enabled = function() return false end, logf = function() end },
        ComicPlate = { show = function() counts.plate = counts.plate + 1 end },
        ProgressToast = { show = function(_, opts)
            assert(type(opts) == "table" and opts.ack == true, "小说等待 ProgressToast 必须带 ack=true")
            counts.toast = counts.toast + 1
        end },
        D = { XUtil = { chapterUrl = function(ch) return ch and ch.url or "" end } },
        SHARED = { services = { toolbar_ui = { _plateTapOpenMenu = function() end } } },
        T = template, _ = function(s) return s end,
    }, { __index = _G })
    local fn = assert(load(block, "open_book_block", "t", env))
    fn()
    return timers, counts, env
end

local timers, counts, env = run_open_block(false, true)
eq(#timers, 1, "漫画未缓存开书应只安排一个延迟加载牌定时器")
eq(counts.plate, 0, "漫画开书不得在点下时立即上加载牌")
eq(counts.toast, 0, "漫画开书不得叠小说 ProgressToast")
assert(timers[1].key:find("open_book.slow_plate", 1, true), "漫画延迟定时器键错误")
eq(timers[1].delay, 2, "漫画加载牌延迟不是 2s")
eq(timers[1].fn(), nil, "延迟回调不应报错")
eq(counts.plate, 1, "超过 2s 仍在加载时应显示加载牌")
env.self._opening_book = false
timers[1].fn()
eq(counts.plate, 1, "开书已结束后禁止补弹加载牌")

local timers2, counts2, env2 = run_open_block(false, false)
eq(#timers2, 1, "小说未缓存开书应只安排一个延迟等待卡定时器")
eq(counts2.toast, 0, "小说正常开书不得立即弹 ProgressToast")
eq(counts2.plate, 0, "小说开书不得弹漫画加载牌")
assert(timers2[1].key:find("open_book.slow_toast", 1, true), "小说延迟定时器键错误")
eq(timers2[1].delay, 2, "小说等待卡延迟不是 2s")
timers2[1].fn()
eq(counts2.toast, 1, "超过 2s 仍在加载时应显示小说等待卡")
env2.self._opening_book = false
timers2[1].fn()
eq(counts2.toast, 1, "小说开书已结束后禁止补弹等待卡")

local timers3, counts3 = run_open_block(true, false)
eq(#timers3, 0, "本地已缓存开书不应安排任何等待 UI")
eq(counts3.toast + counts3.plate, 0, "本地已缓存开书不得弹窗")

-- ② 从生产 comic_open.lua 抽取 waitToast，验证「正在取」toast 延迟且加载牌在时不叠加。
local co_src = read(os.getenv("XREAD_COMIC_OPEN_LUA"))
local s2 = co_src:find("local function waitToast()", 1, true)
local e2 = co_src:find("local function drop_stale", s2, true)
assert(s2 and e2, "comic_open.lua 未找到 waitToast")
local wt_code = co_src:sub(s2, e2 - 1) .. " return waitToast"
local function run_wait_toast()
    local timers, toasts, logs = {}, {}, {}
    local env
    env = setmetatable({
        still_current = function() return env._still end,
        _still = true, plate_active = false,
        Timer = {
            key_for = function(_, key) return "k:" .. tostring(key) end,
            after = function(key, delay, fn, scope) timers[#timers + 1] = { key = key, delay = delay, fn = fn, scope = scope } end,
        },
        self = { _dummy = true }, OPEN_FEEDBACK_DELAY = 2, start_index = 1,
        ComicPlate = { is_active = function() return env.plate_active end },
        Plog = { dlog = function(tag, fmt, ...) logs[#logs + 1] = tostring(tag) .. ":" .. string.format(fmt, ...) end },
        guard = function(fn, ...) return fn(...) end,
        MessageBox = { toast = function(msg, dur) toasts[#toasts + 1] = { msg = msg, dur = dur } end },
        T = template, _ = function(s) return s end,
        _ch_label = "第215话1 天运高原", open_ctx = { scope = {} },
    }, { __index = _G })
    local waitToast = assert(load(wt_code, "comic_wait_toast", "t", env))()
    return waitToast, timers, toasts, logs, env
end

local waitToast, wtimers, wtoasts, wlogs, wenv = run_wait_toast()
waitToast()
eq(#wtimers, 1, "waitToast 未安排延迟定时器")
eq(#wtoasts, 0, "waitToast 不得在下载启动时立即弹 toast")
eq(wtimers[1].delay, 2, "waitToast 延迟不是 2s")
assert(wtimers[1].key:find("comic_open.wait_toast", 1, true), "waitToast 定时器键错误")
wtimers[1].fn()
eq(#wtoasts, 1, "超过 2s 且无加载牌时应提示正在取")
assert(wtoasts[1].msg:find("第215话1 天运高原", 1, true), "正在取文案未使用话名")
wenv._still = false
wtimers[1].fn()
eq(#wtoasts, 1, "开书上下文已过期后禁止补弹 toast")

local waitToast2, wtimers2, wtoasts2, wlogs2, wenv2 = run_wait_toast()
wenv2.plate_active = true
waitToast2()
eq(#wtimers2, 1, "加载牌开启时 waitToast 仍应延迟检查而非立即弹")
wtimers2[1].fn()
eq(#wtoasts2, 0, "加载牌已上屏时不得叠加正在取 toast")
assert(#wlogs2 >= 1 and wlogs2[#wlogs2]:find("toast_skip plate=1", 1, true), "加载牌跳过 toast 缺少日志")

local waitToast3, wtimers3, wtoasts3, _, wenv3 = run_wait_toast()
wenv3._still = false
waitToast3()
eq(#wtimers3, 0, "stale waitToast 不应再安排定时器")

io.write("TC373 UNIT PASS\n")
LUA

KOREADER_DIR=/opt/koreader XREAD_LUA_PATH="$PLUGIN_SRC" \
    /opt/koreader/lib/koreader/luajit "$TMPLUA" >"$RUN_DIR/373_unit.log" 2>&1
rc=$?
cat "$RUN_DIR/373_unit.log" >>"$EMU_LOG" 2>/dev/null || true
rm -f "$TMPLUA"
[ $rc -eq 0 ] || fail "TC-373 开书等待反馈延迟单测失败（见 373_unit.log）"
grep -q "TC373 UNIT PASS" "$RUN_DIR/373_unit.log" || fail "TC-373 单测未输出 TC373 UNIT PASS"

case_finish
