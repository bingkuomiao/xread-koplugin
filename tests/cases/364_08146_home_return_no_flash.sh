#!/bin/bash
# TC-364 0.8.146 日间正文返回首页约 5 秒书架区域闪一下（返回原位刷新不再排延迟 full 补刷）
CASE_ID="364_08146_home_return_no_flash"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-364 0.8.146 返回首页书架不延迟闪刷契约"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C
plugin = Path(os.environ["PLUGIN_SRC"])
def read(key): return C.read_text(key, plugin)

hs = read("home/home_screen")
hv = read("home/home_view")
hr = read("home/home_view_refresh")

# 1) 返回首页/手动刷新的原位链路显式跳过 section 延迟 full 补刷
seg = hs[hs.index("api.refreshHomeInPlace = function"):hs.index("api.showHome = function")]
assert "skip_section_clean = true" in seg, "refreshHomeInPlace 未跳过 section 延迟 full 补刷"
assert "view:updateSection({" in seg, "refreshHomeInPlace 仍应走 updateSection 原位刷新"

# 2) updateSection 把跳过标记透传到 _mark_dirty，并在缓存缺失回退时同步传给 update
assert "local skip_section_clean = opts.skip_section_clean == true" in hr, \
    "updateSection 未读取 skip_section_clean"
assert 'return self:update(self.opts, "section", skip_section_clean)' in hr, \
    "updateSection 回退全量刷新时未透传 skip_section_clean"
assert 'self:_mark_dirty("section", previous_region, skip_section_clean)' in hr, \
    "updateSection 标脏时未透传 skip_section_clean"
assert "function HomeWidget:update(opts, refresh_kind, skip_section_clean)" in hv, \
    "HomeWidget:update 缺少 skip_section_clean 参数"
assert "self:_mark_dirty(refresh_kind or \"full\", previous_region, skip_section_clean)" in hv, \
    "HomeWidget:update 未透传 skip_section_clean"

# 3) _mark_dirty 对 skip 分支只做 ui 局部刷新，同时取消既有延迟补刷；普通 section 切换仍保留补刷
assert "function M._mark_dirty(self, kind, previous_region, skip_section_clean)" in hr, \
    "_mark_dirty 缺少 skip_section_clean 参数"
skip_seg = hr[hr.index('if kind=="section" and skip_section_clean then'):hr.index('elseif kind=="section" then')]
for token in (
    'Repaint.cancel("home.clean." .. tostring(self))',
    'Repaint.setDirty(self,"ui",region)',
):
    assert token in skip_seg, "skip 分支缺少: " + token
assert "Repaint.debounce(" not in skip_seg and "Repaint.full_mode()" not in skip_seg, \
    "skip 分支仍排了延迟 full 补刷"
normal_seg = hr[hr.index('elseif kind=="section" then'):hr.index("        else\n            Repaint.setDirty(self,\"ui\",region)")]
assert 'Repaint.debounce("home.clean." .. tostring(self), clean_delay, task)' in normal_seg, \
    "普通页签切换的延迟 full 补刷被误删"

lj = "/opt/koreader/lib/koreader/luajit"
for key in ("home/home_screen", "home/home_view", "home/home_view_refresh"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(key, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (key, p.stderr)
print("08146_home_return_no_flash_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.146 返回首页闪刷静态契约未通过"

LUA_TEST="/tmp/xread_08146_home_return_no_flash_test.lua"
cat > "$LUA_TEST" <<'LUA'
local plugin_root = assert(arg[1])
local set_dirty_calls, debounce_calls, cancel_calls = {}, {}, {}
package.preload["logger"] = function() return { info = function() end, dbg = function() end, warn = function() end } end
local function copy_region(r)
    return { x = r.x, y = r.y, w = r.w, h = r.h,
        copy = function(self) return copy_region(self) end,
        combine = function(self, other)
            local x = math.min(self.x, other.x); local y = math.min(self.y, other.y)
            local right = math.max(self.x + self.w, other.x + other.w)
            local bottom = math.max(self.y + self.h, other.y + other.h)
            return { x = x, y = y, w = right - x, h = bottom - y,
                copy = function(s) return copy_region(s) end,
                combine = self.combine }
        end }
end
package.preload["ui/geometry"] = function()
    return { new = function(self, t)
        t.copy = function(s) return copy_region(s) end
        t.combine = copy_region({0,0,0,0}).combine
        return t
    end }
end
package.preload["ui/widget/overlapgroup"] = function() return { new = function() return {} end } end
package.path = plugin_root .. "/?.lua;" .. package.path
local Refresh = require("xread.home.home_view_refresh").setup({
    UIManager = { _window_stack = {} },
    Timer = { key_for = function() return "k" end },
    UiScale = { dp = function() return 4 end },
    Memory = { is_low = function() return true end },
    Repaint = {
        setDirty = function(_, mode, region) set_dirty_calls[#set_dirty_calls + 1] = { mode = mode, region = region } end,
        debounce = function(key, delay, fn) debounce_calls[#debounce_calls + 1] = { key = key, delay = delay, fn = fn } end,
        cancel = function(key) cancel_calls[#cancel_calls + 1] = key end,
        full_mode = function() return "full" end,
    },
    Cards = { guard = function(fn, ...) return fn(...) end },
    Layout = {}, IconRegistry = {}, U = {},
    Screen = { getWidth = function() return 100 end, getHeight = function() return 100 end },
    CLEAN_REFRESH_DELAY = 2.8, CLEAN_REFRESH_DELAY_LOW = 5.0,
})

local widget = { section_dimen = { x = 0, y = 40, w = 100, h = 60 } }
Refresh._mark_dirty(widget, "section", nil, true)
assert(#debounce_calls == 0, "skip 分支仍排了延迟补刷")
assert(#set_dirty_calls == 1 and set_dirty_calls[1].mode == "ui", "skip 分支应只做一次 ui 局部刷新")
assert(#cancel_calls == 1 and cancel_calls[1] == "home.clean." .. tostring(widget), "skip 分支未取消已有延迟补刷")

local widget2 = { section_dimen = { x = 0, y = 40, w = 100, h = 60 } }
Refresh._mark_dirty(widget2, "section", nil, false)
assert(#debounce_calls == 1 and debounce_calls[1].delay == 5.0, "普通页签切换应保留 5 秒延迟 full 补刷")
assert(#set_dirty_calls == 2 and set_dirty_calls[2].mode == "ui", "普通 section 首次仍应走 ui 局部刷新")
print("08146_home_return_no_flash_unit=1")
LUA
/opt/koreader/lib/koreader/luajit "$LUA_TEST" "$PLUGIN_SRC" || fail "0.8.146 返回首页闪刷纯 Lua 单测未通过"
[ -f "$LUA_TEST" ] && rm -f "$LUA_TEST"

case_finish
