#!/bin/bash
# TC-314 0.8.80：更多设置行点击失效回归 + 正文设置页改缓存管理同款贴顶卡片。
# ① 全仓异步调用显式 scope（TC-310 已用块级参数切分守护）；
# ② 更多面板行点击通过显式 app scope 的 next_tick 执行动作，不再被 fail-closed 丢弃；
# ③ 书内设置改用 edge 卡片（全宽贴顶、点弹窗外/✕/返回键关闭），不再使用全屏页。
CASE_ID="314_0880_more_click_and_book_settings_card"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-314 更多设置行点击与正文设置卡片样式"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

assert __import__("os").environ["XREAD_VERSION_LINE"] in read("_meta"), "版本号与 _meta 不一致"

mp = read("panels/more_panel")
assert "SHARED.services.lifecycle.next_tick(function()" in mp, "更多面板行点击缺少 next_tick 回调"
assert "end, SHARED.services.lifecycle.app())" in mp, "更多面板 next_tick 未显式传 app scope"
assert "end, Timer.app_scope())" in read("feature/feature_home"), "首页搜索 next_tick 缺少显式 scope"
assert "end, Timer.book_scope())" in read("feature/cache/comic_open"), "漫画延迟回收 Timer.fire 缺少显式 scope"
assert "end, Timer.app_scope())" in read("panels/progress_toast"), "进度提示续跑 Timer.fire 缺少显式 scope"
assert "end, Timer.app_scope())" in read("quick/local_books"), "本地书架封面补全 Timer.fire 缺少显式 scope"
assert "end, scope)" in read("session/open_chapter"), "切章后批量清理 next_tick 缺少显式 scope"

bsp = read("panels/book_settings_panel")
for token in (
    "MenuBuilder.layout{ edge = true }",
    "MB.card_panel{",
    "W = L.W, face_title = face_title",
    "edge = true, gap_top = pad, gap_bottom = 0",
    "on_close = closePanel",
):
    assert token in bsp, "书内设置贴顶卡片契约缺失: %s" % token
assert "点右上角 ✕ 或弹窗外区域关闭。" not in bsp, "书内设置应去掉底部关闭提示"
i_page, i_sync, i_catalog = (bsp.index('groupTitle(_("%s"))' % t) for t in ("页面管理", "同步管理", "目录管理"))
assert i_page < i_sync < i_catalog, "书内设置分组顺序应为 页面管理 → 同步管理 → 目录管理"
assert "fullscreen = true" not in bsp and "MenuBuilder.show_panel" not in bsp, "书内设置仍走全屏 show_panel"

mb = read("panels/menu_builder")
assert "function MenuBuilder.layout(opts)" in mb and "opts.edge == true" in mb and "(fullscreen or" in mb, \
    "MenuBuilder.layout 未支持 edge 全宽贴顶"
assert "edge = opts.edge == true or fullscreen" in mb, "card_panel 缺少 edge 分支"
assert 'align = edge and "top" or nil' in mb and "dim_backdrop = not fullscreen" in mb, "贴顶卡片定位/遮罩异常"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("panels/more_panel", "panels/book_settings_panel", "panels/menu_builder",
            "feature/feature_home", "feature/cache/comic_open", "panels/progress_toast",
            "quick/local_books", "session/open_chapter"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0880_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.80 静态契约未通过"

PLUGIN_SRC="$PLUGIN_SRC" /opt/koreader/lib/koreader/luajit - <<'LUA' || fail "更多面板行点击运行时冒烟未通过"
local root = assert(os.getenv("PLUGIN_SRC"))
local queued = {}
local ui = {
    _window_stack = {},
    nextTick = function(_, fn) queued[#queued + 1] = fn end,
    isWidgetShown = function(_, w) return w ~= nil end,
    close = function() end,
}
package.loaded["ui/uimanager"] = ui
package.preload["ui/uimanager"] = function() return ui end
package.preload["logger"] = function() return { info = function() end, dbg = function() end, warn = function() end } end
package.preload["gettext"] = function() return function(s) return s end end
package.preload["ffi/blitbuffer"] = function()
    return { COLOR_BLACK = 1, COLOR_WHITE = 2, COLOR_GRAY_6 = 3, COLOR_GRAY_D = 4 }
end
package.preload["ui/font"] = function() return { getFace = function() return {} end } end
package.preload["ui/geometry"] = function()
    local G = {}
    function G:new(o) return o or {} end
    return G
end
package.preload["device"] = function()
    return { screen = { getWidth = function() return 1072 end, getHeight = function() return 1448 end,
        scaleBySize = function(_, n) return n end } }
end
local function scoped()
    return {
        safe = function(fn, ...) local ok, a = pcall(fn, ...); return ok, a end,
        probe = function(fn, ...) return pcall(fn, ...) end,
        scope = function() return scoped() end,
    }
end
package.preload["xread.core.err"] = function() return { scope = function() return scoped() end } end
package.preload["xread.core.perf"] = function() return { begin = function() end, finish = function() end } end
local closed_dialog, closed_mode
package.preload["xread.uikit.repaint"] = function()
    return { close = function(d, mode) closed_dialog, closed_mode = d, mode end }
end
package.preload["xread.core.autotest"] = function()
    return { enabled = function() return false end, log = function() end, logf = function() end }
end
package.preload["xread.uikit.ui_common"] = function()
    return { closeButtonSize = function() return 40 end,
        closeButtonAtEdge = function() return { kind = "close" } end }
end
package.preload["xread.uikit.icon_registry"] = function() return { widget = function() return {} end } end
package.preload["xread.panels.menu_builder"] = function()
    return { panel_header = function(o) return { header = o and o.title } end,
        divider = function() return { kind = "divider" } end }
end
local function class(parent)
    local c = {}
    c.__index = c
    if parent then setmetatable(c, { __index = parent }) end
    function c:extend(fields)
        local sub = fields or {}
        sub.__index = sub
        setmetatable(sub, { __index = self })
        return sub
    end
    function c:new(o)
        o = o or {}
        setmetatable(o, { __index = self })
        if type(o.init) == "function" then o:init() end
        return o
    end
    function c:getSize() return { w = 100, h = 100 } end
    function c:paintTo() end
    return c
end
for _, path in ipairs({
    "ui/widget/verticalgroup", "ui/widget/horizontalgroup", "ui/widget/horizontalspan",
    "ui/widget/verticalspan", "ui/widget/container/framecontainer", "ui/widget/container/centercontainer",
    "ui/widget/container/leftcontainer", "ui/widget/textboxwidget", "ui/widget/textwidget",
    "ui/gesturerange",
}) do
    package.preload[path] = function() return class(nil) end
end
package.preload["ui/widget/container/inputcontainer"] = function() return class(nil) end
package.preload["xread.uikit.modal"] = function()
    return { show = function(o) return { modal_opts = o, _shown = true } end }
end
package.path = root .. "/?.lua;" .. package.path
local LC = require("xread.core.lifecycle")
LC.acquire("app", "app")
local runtime = {}
local SHARED = {
    runtime = {
        get = function(_, k) return runtime[k] end,
        set = function(_, k, v) runtime[k] = v end,
    },
    services = { lifecycle = LC, menu_entries = {} },
}
local MP = require("xread.panels.more_panel")
MP.setup({ SHARED = SHARED })
local fired, rows_map = 0, nil
SHARED.services.menu_entries.showMoreListPanel({}, "更多设置", {
    { key = "cache", label = "缓存管理", callback = function() fired = fired + 1 end },
}, { half_screen = true, on_rows_built = function(m) rows_map = m end })
assert(rows_map and rows_map.cache, "更多面板未构建行")
assert(#queued == 0, "点击前不应有 nextTick")
rows_map.cache:onTap()
assert(closed_dialog ~= nil and closed_mode == "defer", "行点击未按 defer 关闭面板")
assert(#queued == 1, "行点击未排队下一 tick 动作（缺少显式 scope 或被 fail-closed 丢弃）")
assert(fired == 0, "行点击动作应延后到下一 tick 执行")
assert(LC.stats().missing_scope == 0, "更多面板 next_tick 缺少显式 scope")
queued[1]()
assert(fired == 1, "下一 tick 后行点击动作未执行")
local before = fired
rows_map = nil
SHARED.services.menu_entries.showMoreListPanel({}, "更多设置", {
    { key = "cache", label = "缓存管理", callback = function() fired = fired + 1 end },
}, { half_screen = true, on_rows_built = function(m) rows_map = m end })
rows_map.cache:onTap()
assert(#queued == 2, "第二次行点击未排队")
LC.close("app", "test")
queued[2]()
assert(fired == before, "scope 关闭后迟到的行点击动作不应执行")
print("more_row_click_runtime=PASS")
LUA

case_finish