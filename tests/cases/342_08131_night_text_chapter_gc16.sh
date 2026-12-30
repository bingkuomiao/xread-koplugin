#!/bin/bash
# TC-342 0.8.138：夜间文字书同章局部非闪 GC16 / 章节切换与跳转 UPDATE_MODE_FULL 硬件全刷
CASE_ID="342_08131_night_text_chapter_gc16"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-342 0.8.138 夜间文字章节切换硬件 FULL 全刷契约"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return C.read_text(rel, plugin)

version = read("_meta").split('version = "')[1].split('"')[0]
assert tuple(int(x) for x in version.split(".")) >= (0, 8, 138), f"版本号低于 0.8.138：{version}"

rp = read("uikit/repaint")
for token in (
    "night text full",
    'night_call_full(orig, self, nil, dither)',
    "set_night_text_chapter_resolver",
    "_night_text_chapter_resolver",
    "_night_text_chapter",
):
    assert token in rp, "repaint 缺少章节硬件 FULL 全刷契约: %s" % token
for token in ("NIGHT_TEXT_CLEAR_EVERY", "_night_text_surfaces", "night_region_area",
              'require("xread.core.local_util")', 'require("xread.core.shared")'):
    assert token not in rp, "repaint 仍残留旧清底或新增越层依赖: %s" % token
# 同章翻页仍走局部 UI（ui + region），不得被改成 full；章节切换才走 night_call_full。
assert 'night_call_base(orig, self, "ui", nil, dither)' not in rp, "章节切换仍残留整屏 ui 非闪清底"

rpage = read("quick/reader_page")
for token in ("Repaint.set_night_text_chapter_resolver(function(ui, pageno)",
              'return pageChapterIndex(ui, pageno, SHARED.session:get("chapters"),'):
    assert token in rpage, "reader_page 未装配章节解析器: %s" % token

lj = "/opt/koreader/lib/koreader/luajit"
p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path("uikit/repaint", plugin)],
                   capture_output=True, text=True)
assert p.returncode == 0, f"repaint 语法错误: {p.stderr}"
print("08138_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.138 章节硬件 FULL 全刷静态契约未通过"

cat > /tmp/xread_08131_night_text_chapter.lua <<'LUA'
local plugin_root = assert(arg[1])
local calls, logs = {}, {}
local UIManager = { _window_stack = {}, _refresh_stack = {}, _repaint = function() end }
UIManager._refresh = function(_, mode, region, dither)
    calls[#calls + 1] = { mode = mode, region = region, dither = dither }
end
UIManager.setDirty = function(self, _, mode, region, dither) return self:_refresh(mode, region, dither) end
UIManager.show = function(self, _, mode, region, dither) return self:_refresh(mode, region, dither) end
package.preload["ui/uimanager"] = function() return UIManager end
package.preload["xread.core.timer"] = function() return {
    after = function() return "t" end, cancel = function() end, after_global = function() return "t" end,
} end
package.preload["logger"] = function() return {
    info = function(...)
        local parts = {}
        for i = 1, select("#", ...) do parts[#parts + 1] = tostring(select(i, ...)) end
        logs[#logs + 1] = table.concat(parts, " ")
    end,
    dbg = function() end, warn = function() end,
} end
package.preload["ui/geometry"] = function() return { new = function(self, t) return t end } end
package.preload["xread.uikit.modal_geometry"] = function() return {} end
local function scoped_safe(fn, ...)
    if type(fn) ~= "function" then return false end
    local ok, a = pcall(fn, ...)
    if ok then return true, a end
    return false
end
package.preload["xread.core.err"] = function()
    return { scope = function() return { safe = scoped_safe, probe = function(fn, ...) return pcall(fn, ...) end } end,
        probe = function(m, o, fn, ...) return pcall(fn, ...) end,
        safe = function(m, op, ctx, fn, ...) if type(fn) ~= "function" then return false end local ok, a = pcall(fn, ...); if ok then return a end; return false end }
end
local screen = { night_mode = true, waveform_ui = 3, waveform_full = 2,
    refreshUIImp = function(self) self._last_wave = self.waveform_ui end }
local device = { hasEinkScreen = function() return true end, screen = screen }
package.preload["device"] = function() return device end
local pages = { page = 1, chapter = 1 }
package.path = plugin_root .. "/?.lua;" .. package.path
local R = require("xread.uikit.repaint")
R.disable_auto_full_refresh()
R.set_night_text_chapter_resolver(function(ui, pageno) return pages.chapter end)

local doc = { file = "/books/a.txt", getCurrentPage = function(self) return pages.page end }
local reader = { widget = { name = "ReaderUI", document = doc } }
local home = { widget = { name = "xread_home" } }
local region = { x = 10, y = 20, w = 300, h = 500 }
UIManager._window_stack = { reader }

local function page_call(p, ch)
    pages.page, pages.chapter = p, ch
    UIManager:_refresh("full", region, false)
    return calls[#calls]
end

-- 1) 同章连续翻 6 页：全部只走局部 ui（GC16 非闪），不触发整屏 full。
local first = page_call(3, 1)
assert(first.mode == "ui" and first.region == region, "首屏夜间文字未走局部 ui")
for p = 4, 8 do
    local c = page_call(p, 1)
    assert(c.mode == "ui" and c.region == region, "同章翻页不应触发整屏 full page=" .. p)
end
for i = 1, #calls do assert(calls[i].mode ~= "full", "同章翻页出现硬件 full 闪白") end
for i = 1, #logs do assert(not logs[i]:find("night text full", 1, true), "同章翻页不应记录章节 full") end

-- 2) 章节切换：触发整屏（region=nil）+ mode="full"（UPDATE_MODE_FULL 硬件全刷）。
local ch = page_call(9, 2)
assert(ch.mode == "full" and ch.region == nil, "章节切换未发整屏 full 硬件全刷")
local hit = false
for i = 1, #logs do if logs[i]:find("night text full", 1, true) then hit = true end end
assert(hit, "章节切换未记录 night text full 日志")

-- 3) 新章内继续翻页回到局部 ui，不重复整屏。
local c10 = page_call(10, 2)
assert(c10.mode == "ui" and c10.region == region, "新章内翻页不应再次整屏全刷")

-- 4) 下一份文档加载（跨文件且跨章）同样触发一次整屏 full 硬件全刷。
doc.file = "/books/a_2.txt"
pages.page, pages.chapter = 1, 3
UIManager:_refresh("full", region, false)
local cfile = calls[#calls]
assert(cfile.mode == "full" and cfile.region == nil, "跨文件跨章未触发整屏 full 全刷")

-- 5) 回首页重置章节状态；重新开书首屏不误触发章节整屏全刷。
UIManager._window_stack = { home }
UIManager:_refresh("full", region, false)
UIManager._window_stack = { reader }
doc.file = "/books/a.txt"
local reopen = page_call(9, 2)
assert(reopen.mode == "ui" and reopen.region == region, "重新开书首屏误触发章节整屏全刷")
assert(type(screen.refreshUIImp) == "function", "screen stub 丢失")
screen:refreshUIImp(0, 0, 10, 10, false)
assert(screen._last_wave == screen.waveform_full and screen.waveform_ui == 3, "同章 ui 未换 GC16 并恢复")
print("08138_night_text_chapter_unit=1")
LUA
/opt/koreader/lib/koreader/luajit /tmp/xread_08131_night_text_chapter.lua "$PLUGIN_SRC"
[ "$?" -eq 0 ] || fail "0.8.138 夜间文字章节硬件 FULL 全刷单测未通过"

case_finish