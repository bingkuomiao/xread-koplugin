#!/bin/bash
# TC-178 全盘扫描挪空闲期（0.7.17）
# 背景：0.7.15 给额度回收加的 30s 冷却只是「慢过一次就别再扫」的被动降频；真正慢的那
#   一次仍是主线程同帧把目录扫完（关书回书架、预取连落几话都会撞上）。
# 0.7.17：新增 core/idle.lua —— 装 UIManager 的 InputEvent 钩子记最后一次输入，
#   due(quiet, waited, opts) 纯判定：距上次输入 ≥ quiet 秒 或 已排队 ≥ max_wait 秒才放行
#   （max_wait 防一直翻页时全局回收饿死；同键重排不重置起算点）。
#   接线两处：chapter_cache:gcSoon（原 Timer.after 8s）→ Idle.schedule；
#   comic_open 的全局 trimGlobal 拆成 compute_global_trim → schedule_global_trim，
#   单书 trimBook 仍当拍做完。
# 断言：① due 打表（边界/缺参/默认值）；② 钩子只装一次且名为 InputEvent；
#       ③ 空闲即跑、有输入继续等；④ 同键重排不重置 max_wait；⑤ cancel 后不再触发；
#       ⑥ 静态接线：两处都走 Idle，单书裁剪不含 trimGlobal，无裸 scheduleIn。
CASE_ID="178_idle_scan"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-178 全盘扫描挪空闲期"

TMPLUA=$(mktemp /tmp/xread_idle_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
local K = os.getenv("KOREADER_DIR")
package.path = os.getenv("XREAD_LUA_PATH") .. "/?.lua;"
    .. K .. "/lib/koreader/common/?.lua;" .. K .. "/lib/koreader/?.lua;" .. package.path
package.cpath = K .. "/lib/koreader/?.so;" .. K .. "/lib/koreader/libs/?.so;" .. package.cpath
package.loaded["logger"] = { warn = function() end, info = function() end, err = function() end, dbg = function() end }

-- 假 UIManager：单调钟可控 + 捕获钩子 + 捕获 scheduleIn 队列
local now, hook_name, hook_fn, queue, reg_count = 100, nil, nil, {}, 0
package.loaded["ui/uimanager"] = {
    getElapsedTimeSinceBoot = function() return now end,
    event_hook = { register = function(_, name, fn)
        reg_count = reg_count + 1
        hook_name, hook_fn = name, fn
    end },
    scheduleIn = function(_, delay, fn) queue[#queue + 1] = { delay = delay, fn = fn } end,
    unschedule = function() end,
}

local Idle = require("xread.core.idle")
local function fail(msg) io.write("FAIL: " .. msg .. "\n"); os.exit(1) end
local function eq(a, b, msg)
    if a ~= b then fail(string.format("%s（实际 %s，期望 %s）", msg, tostring(a), tostring(b))) end
end
-- 跑掉队列里最新的一拍（模拟 UIManager 定时器到点）。取末尾：同键重排后旧拍已作废，
-- 最新那拍才是 Timer 任务表里活着的那个。
local function step()
    local t = table.remove(queue)
    if t then t.fn() end
    return t
end

-- ① due 打表
eq(Idle.due(1.4, 0, { quiet = 1.5, max_wait = 30 }), "wait", "未到 quiet 应等")
eq(Idle.due(1.5, 0, { quiet = 1.5, max_wait = 30 }), "run", "正好到 quiet 应跑")
eq(Idle.due(0, 29.9, { quiet = 1.5, max_wait = 30 }), "wait", "未到 max_wait 应等")
eq(Idle.due(0, 30, { quiet = 1.5, max_wait = 30 }), "run", "到 max_wait 应跑（防饿死）")
eq(Idle.due(nil, nil), "wait", "缺参按 0：不放行")
eq(Idle.due(1.5, nil), "run", "缺 waited 只按 quiet 判")
eq(Idle.due(1.5, 0), "run", "默认 quiet=1.5")
eq(Idle.due(1.4, 0, { quiet = 0 }), "run", "quiet 可配为 0（立即跑）")
eq(Idle.due(0, 5, { max_wait = 5 }), "run", "max_wait 可配")

-- ② 钩子只装一次，名字是 InputEvent（AutoSuspend 用的同一个信号）
local fired = 0
Idle.schedule("k1", function() fired = fired + 1 end, { quiet = 2, max_wait = 10, step = 0.5 })
eq(reg_count, 1, "首次排队应装钩子")
eq(hook_name, "InputEvent", "应挂 InputEvent 钩子")
eq(queue[1] and queue[1].delay, 0.5, "首拍按 step 定时")
Idle.schedule("k1", function() fired = fired + 1 end, { quiet = 2, max_wait = 10, step = 0.5 })
eq(reg_count, 1, "再次排队不应重复装钩子")

-- ③ 空闲（一直没输入）才跑：先 wait 一拍，等 quiet 够了再跑
Idle.cancel("k1")
queue = {}
fired = 0
now = 200
hook_fn()                        -- 最后一次输入 = 200
Idle.schedule("k1", function() fired = fired + 1 end, { quiet = 2, max_wait = 10, step = 0.5 })
now = 200.5
step()                           -- quiet=0.5 < 2 → 继续等
eq(fired, 0, "刚到 0.5s 不应跑")
eq(#queue, 1, "应重排下一拍")
now = 201.4
hook_fn()                        -- 用户又点了 → 重新计时
now = 202
step()                           -- quiet=0.6（距 201.4）→ 等待
eq(fired, 0, "有新输入应继续等")
now = 203.4
hook_fn()                        -- 最后输入 203.4
now = 203.5
step()                           -- quiet=0.1 → 等
eq(fired, 0, "输入后 0.1s 不跑")
now = 205.5
step()                           -- quiet=2.1 ≥ 2 → 跑
eq(fired, 1, "无输入满 quiet 秒应执行")
eq(#queue, 0, "跑完不再重排")

-- ④ 同键重排不重置 max_wait：一直有输入也能在 max_wait 到点后跑
queue = {}
fired = 0
now = 300
Idle.schedule("k2", function() fired = fired + 1 end, { quiet = 100, max_wait = 3, step = 1 })
for i = 1, 4 do
    now = 300 + i
    hook_fn()                    -- 每拍都有输入，quiet 恒为 0
    Idle.schedule("k2", function() fired = fired + 1 end, { quiet = 100, max_wait = 3, step = 1 })
    step()
    if fired > 0 then break end
end
eq(fired, 1, "一直翻页也必须在 max_wait 到点后跑一次（同键重排不重置起算点）")

-- ⑤ cancel 撤销后不再触发
queue = {}
fired = 0
now = 400
Idle.schedule("k3", function() fired = fired + 1 end, { quiet = 1, max_wait = 10, step = 0.5 })
Idle.cancel("k3")
now = 410
local stale = table.remove(queue)
if stale then stale.fn() end    -- Timer 侧已置空任务表，迟到的拍应变成空操作
eq(fired, 0, "cancel 后迟到的拍不应再执行")

io.write("OK\n")
LUA

out=$(cd "$KOREADER_DIR" && KOREADER_DIR="$KOREADER_DIR" XREAD_LUA_PATH="$PLUGIN_SRC" ./lib/koreader/luajit "$TMPLUA" 2>&1)
rc=$?
rm -f "$TMPLUA"
if [ "$rc" -ne 0 ] || [ "$out" != "OK" ]; then
    fail "空闲调度单测失败：$(echo "$out" | tail -5)"
fi
log "  due 打表 / InputEvent 钩子 / 空闲才跑 / max_wait 防饿死 / cancel PASS"

# ⑥ 静态接线：两处全扫都走 Idle，且单书裁剪不再夹带全局回收
python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

idle = __import__("xread_contract").resolve_path("core/idle", root).read_text(encoding="utf-8")
assert 'UIManager.event_hook:register("InputEvent"' in idle, "idle 未挂 InputEvent"
assert "UIManager:getElapsedTimeSinceBoot()" in idle, "idle 没用 UIManager 单调钟"
assert "scheduleIn" not in idle, "idle 不许裸用 scheduleIn（R5：不可撤、抛错会冒到 _checkTasks）"
assert "since[key] = since[key] or clock()" in idle, "同键重排会重置 max_wait 起算点"
assert "function M.due(quiet_s, waited_s, opts)" in idle, "缺 due 纯判定"
assert "Timer.after(key, step, tick, scope)" in idle, "重排未走 core/timer"

ch = __import__("xread_contract").resolve_path("cache/chapter_cache", root).read_text(encoding="utf-8")
assert 'Idle.schedule("chapter_cache.gc"' in ch, "gcSoon 未走空闲调度"
assert 'Timer.after("chapter_cache.gc", 8' not in ch, "gcSoon 仍在用固定 8s 延时"
assert "{ quiet = 2, max_wait = 30 }" in ch, "gcSoon 的 quiet/max_wait 参数不对"
assert 'require("xread.core.idle")' in ch, "chapter_cache 未 require idle"

co = __import__("xread_contract").resolve_path("feature/cache/comic_open", root).read_text(encoding="utf-8")
assert 'Idle.schedule("cache.comic.global"' in co, "漫画全局回收未走空闲调度"
assert "{ quiet = 2, max_wait = 20 }" in co, "漫画全局回收的 quiet/max_wait 参数不对"
assert "schedule_global_trim(P, C, book, around)" in co, "trim_comic_cache 未调用全局空闲回收"
assert "local function compute_global_trim(P, C)" in co, "缺 compute_global_trim"
assert "P.ComicCache.trimGlobal(P.BOOK_DIR, C.quota_mb, protect)" in co, "trimGlobal 调用丢了"
# 单书裁剪 compute_trim 的函数体里不许再出现 trimGlobal（拆干净）
i0 = co.find("local function compute_trim(P, C)")
i1 = co.find("local function compute_global_trim(P, C)")
assert 0 < i0 < i1, "compute_trim 位置异常"
assert "trimGlobal" not in co[i0:i1], "compute_trim 仍夹带全局 trimGlobal"
assert "compute_trim(P, { book = book, around = around, reading = reading" in co, "单书裁剪入参丢了"
# 空闲回调里按当时的 SHARED.session:get("index") 重算保护窗口（排队期间可能已翻页/换书）
i2 = co.find("local function schedule_global_trim")
assert 'tonumber(P.SHARED.session:get("index"))' in co[i1:i2], "全局回收未按当时的阅读话号重算保护"
print("OK")
PY
[ "$?" -eq 0 ] || fail "空闲调度静态接线断言失败"
log "  gcSoon / 漫画全局回收接线 + 单书裁剪拆分 + 无裸 scheduleIn PASS"

case_finish
