#!/bin/bash
# TC-402 0.8.182 审查修复第二十八轮：壁纸同步降级分支捕获同步异常并统一收尾，
# 避免 Sync:sync 抛错后 _wallpaper_syncing 永久卡死、任务 scope 未关闭、后续同步被忽略。
CASE_ID="402_08182_review_fixes_round28"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-402 审查修复第二十八轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY2'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
wp = C.read_text("menus/update_wallpaper", plugin)
fallback = wp[wp.index('runQuiet(self, function()'):]
assert 'local ok, res, raw_err = guard(function()' in fallback, "降级分支未用 guard 捕获同步异常"
assert 'return Sync:sync{ timeout = 20 }' in fallback, "降级分支缺少同步调用"
assert 'finish(false, { err = tostring(raw_err or res or "同步失败") })' in fallback, \
    "降级分支异常时未走统一 finish 收尾"
assert 'local res = Sync:sync{ timeout = 20 }' not in wp, "降级分支仍保留未捕获异常的旧写法"
lj = "/opt/koreader/lib/koreader/luajit"
p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path("menus/update_wallpaper", plugin)], capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 menus/update_wallpaper: {p.stderr}"
print("review_fixes_round28_static=PASS")
PY2
[ "$?" -eq 0 ] || fail "第二十八轮审查修复静态契约未通过"

PLUGIN_SRC="$PLUGIN_SRC" /opt/koreader/lib/koreader/luajit - <<'LUA'
local plugin_src = assert(os.getenv("PLUGIN_SRC"))
package.path = plugin_src .. "/?.lua;" .. package.path

local function guard(fn, ...)
    local res = { pcall(fn, ...) }
    if res[1] then return true, unpack(res, 2, #res) end
    return false, "EUI0001", tostring(res[2])
end

local progress_shows, progress_closes, trapper_clears, close_calls = 0, 0, 0, {}
local shows = {}
local ProgressToast = {
    show = function() progress_shows = progress_shows + 1 end,
    close = function() progress_closes = progress_closes + 1 end,
    update = function() end,
}
local Trapper = { clear = function() trapper_clears = trapper_clears + 1 end }
local LC = {
    app = function() return "app" end,
    task = function(name, parent) return { name = name, parent = parent } end,
    close = function(scope, reason) close_calls[#close_calls + 1] = { scope = scope, reason = reason } end,
    add_cleanup = function() return {} end,
}
local SHARED = {
    services = {
        menu_entries = {},
        settings_log = { getSetting = function(_, _, d) return d end },
        feedback = { showInfo = function(_, opts) shows[#shows + 1] = opts end },
        lifecycle = LC,
        backend = {
            runQuiet = function(_, fn)
                local ok, err = pcall(fn)
                if not ok then
                    ProgressToast.close()
                    Trapper.clear()
                    shows[#shows + 1] = { title = "runQuiet", msg = tostring(err) }
                end
            end,
        },
    },
}

local sync_calls = 0
local sync_mode = "throw"
local WallpaperSyncStub = {}
function WallpaperSyncStub:new(opts)
    return {
        sync = function()
            sync_calls = sync_calls + 1
            if sync_mode == "throw" then error("sync boom") end
            if sync_mode == "ok" then
                return { ok = true, downloaded = 2, skipped = 1, removed = 0, failed = 0 }
            end
            return { ok = false, err = "网络失败" }
        end,
    }
end
package.preload["xread.menus.wallpaper_sync"] = function() return WallpaperSyncStub end

local WP = require("xread.menus.update_wallpaper")
local deps = {
    Subproc = { available = function() return false end },
    json_update = { encode = function() return "{}" end, decode = function() return {} end },
    ProgressToast = ProgressToast,
    Trapper = Trapper,
    guard = guard,
    logger = { info = function() end, warn = function() end },
    T = function(s) return s end,
    _ = function(s) return s end,
}
local env = {
    Net = {},
    SHARED = SHARED,
    now_ms = function() return 0 end,
}
WP.setup({}, env, deps)
local api = SHARED.services.menu_entries

-- 场景一：降级分支同步抛异常，也必须复位状态并关闭任务 scope。
local plugin = { client = {} }
api.syncWallpapers(plugin)
assert(sync_calls == 1, "降级分支未调用同步")
assert(plugin._wallpaper_syncing == false, "同步异常后 _wallpaper_syncing 卡死")
assert(#close_calls == 1 and close_calls[1].reason == "done", "同步异常后任务 scope 未关闭")
assert(progress_shows == 1 and progress_closes >= 1, "同步异常后未关闭进度提示")
assert(#shows == 1 and shows[1].title == "同步失败", "同步异常后未提示失败")
assert(tostring(shows[1].msg):find("sync boom", 1, true) ~= nil, "同步异常后失败提示缺少原因")
assert(trapper_clears >= 1, "同步异常后未清理遮罩")
print("review_fixes_round28_throw=PASS")

-- 场景二：异常后再次触发应可正常进入同步，而不是被永久忽略。
sync_mode = "fail"
api.syncWallpapers(plugin)
assert(sync_calls == 2, "异常后后续同步被忽略")
assert(plugin._wallpaper_syncing == false, "失败返回后 _wallpaper_syncing 未复位")
assert(#close_calls == 2 and close_calls[2].reason == "done", "失败返回后任务 scope 未关闭")
assert(#shows == 2 and shows[2].msg == "网络失败", "失败返回提示错误")
print("review_fixes_round28_retry=PASS")

-- 场景三：正常成功路径保持完成提示。
sync_mode = "ok"
api.syncWallpapers(plugin)
assert(sync_calls == 3, "成功路径未调用同步")
assert(plugin._wallpaper_syncing == false, "成功路径未复位状态")
assert(#close_calls == 3 and close_calls[3].reason == "done", "成功路径未关闭任务 scope")
assert(#shows == 3 and shows[3].msg:find("同步完成", 1, true) ~= nil, "成功路径提示错误")
print("review_fixes_round28_success=PASS")
LUA
[ "$?" -eq 0 ] || fail "第二十八轮壁纸同步降级异常运行态用例未通过"

case_finish
