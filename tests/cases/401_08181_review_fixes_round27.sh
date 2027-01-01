#!/bin/bash
# TC-401 0.8.181 审查修复第二十七轮：冷启动活动 ReaderUI 缺 runtime.ui/菜单未就绪时，
# 「系统管理」不得调用 FileManager:showFiles 关闭阅读；同时应把 ReaderUI.instance 纳入菜单候选。
CASE_ID="401_08181_review_fixes_round27"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-401 审查修复第二十七轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY2'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
fh = C.read_text("feature/feature_home", plugin)
assert 'Safe.probe(require, "apps/reader/readerui")' in fh, "未探测 ReaderUI.instance"
assert 'local reader_inst = ok_r and ReaderUI and ReaderUI.instance or nil' in fh, "未缓存活动 ReaderUI.instance"
assert 'local function alive_ui(ui)' in fh and 'if ui.document then return true end' in fh, \
    "活动阅读器判定未覆盖 document 已就绪但菜单尚未创建的冷启动状态"
assert 'reader_inst ~= nil and reader_inst ~= ui and alive_ui(reader_inst)' in fh, \
    "reader_alive 未回退检查 ReaderUI.instance"
assert 'add_candidate(reader_inst)' in fh, "ReaderUI.instance 未加入系统菜单候选"
i_guard = fh.index('reader_alive(SHARED.runtime:get("ui"))')
i_show = fh.index("FileManager:showFiles()", i_guard)
assert i_guard < i_show, "FileManager:showFiles 仍在活动 ReaderUI 判定之前"
# 语法检查：修改后的模块可被 luajit 正常加载编译
lj = "/opt/koreader/lib/koreader/luajit"
p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path("feature/feature_home", plugin)], capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 feature/feature_home: {p.stderr}"
print("review_fixes_round27_static=PASS")
PY2
[ "$?" -eq 0 ] || fail "第二十七轮审查修复静态契约未通过"

PLUGIN_SRC="$PLUGIN_SRC" /opt/koreader/lib/koreader/luajit - <<'LUA'
local plugin_src = assert(os.getenv("PLUGIN_SRC"))
package.path = plugin_src .. "/?.lua;" .. package.path

local function make_err()
    local E = {}
    E.scope = function() return E end
    E.probe = function(fn, ...)
        local ok, r = pcall(fn, ...)
        if ok then return true, r end
        return false, r
    end
    E.safe = function(a, b, c, fn, ...)
        if type(a) == "function" then return E.probe(a, b) end
        return E.probe(fn, ...)
    end
    return E
end
local ErrStub = make_err()
package.preload["xread.core.err"] = function() return ErrStub end

local UIManagerStub = { _window_stack = {} }
package.preload["ui/uimanager"] = function() return UIManagerStub end

local ContextStub = {}
function ContextStub.current(owner) return owner and owner.ui or nil end
function ContextStub.in_stack(ui)
    local stack = UIManagerStub._window_stack
    for _, entry in ipairs(stack) do
        if entry.widget == ui then return true end
    end
    return false
end
package.preload["xread.core.context"] = function() return ContextStub end

local toast_calls = {}
local MessageBoxStub = { toast = function(msg) toast_calls[#toast_calls + 1] = msg end }
package.preload["xread.panels.message_box"] = function() return MessageBoxStub end
package.preload["xread.core.autotest"] = function()
    return { enabled = function() return false end, log = function() end, logf = function() end, flush = function() end }
end
package.preload["logger"] = function() return { dbg = function() end, warn = function() end, info = function() end } end
package.preload["gettext"] = function() return function(s) return s end end
package.preload["ffi/util"] = function() return { template = function(fmt) return fmt end } end
package.preload["xread.uikit.layout"] = function() return {} end

local raise_calls = 0
package.preload["xread.home.home_view"] = function()
    return { raise = function() raise_calls = raise_calls + 1 end, is_shown = function() return true end }
end
package.preload["xread.home.hero_info"] = function() return { build = function() return {} end } end
package.preload["xread.uikit.repaint"] = function()
    return {
        commit = function() end, flush_deferred = function() end,
        debounce = function() end, cancel = function() end,
    }
end
package.preload["xread.panels.progress_toast"] = function() return {} end
package.preload["xread.core.activity_status"] = function() return {} end
local next_tick_calls = 0
local TimerStub = {
    next_tick = function(fn, scope) next_tick_calls = next_tick_calls + 1 end,
    app_scope = function() return "app" end,
    fire = function() end,
    cancel = function() end,
}
package.preload["xread.core.timer"] = function() return TimerStub end
package.preload["xread.reader.reader_night"] = function() return {} end
package.preload["xread.core.subproc"] = function() return {} end
package.preload["xread.core.poll"] = function() return {} end
package.preload["xread.core.json"] = function() return {} end
package.preload["xread.feature.home_sync"] = function()
    return { setup = function() return {} end }
end
package.preload["xread.home.home_screen"] = function() return { setup = function() end } end
package.preload["xread.home.home_ticker"] = function() return { setup = function() end } end
package.preload["xread.book.bookshelf_view"] = function() return { setup = function() end } end

local runtime_ui = nil
local runtime = {}
function runtime:get(key)
    if key == "ui" then return runtime_ui end
    return nil
end
local hooks = {}
function hooks:register() end
local SHARED = { services = {}, runtime = runtime, hooks = hooks }
local env = { XRead = {}, SHARED = SHARED, LocalUtil = {} }
local FeatureHome = require("xread.feature.feature_home")
FeatureHome.setup(env)
local api = SHARED.services.home

local function make_reader(name, in_stack)
    local ui = { document = { file = "/books/demo.lua" } }
    local menu = { name = name or "ReaderMenu", shown = 0 }
    function menu:onShowMenu()
        self.shown = self.shown + 1
        self.menu_container = { widget = "reader_menu_container" }
        UIManagerStub._window_stack[#UIManagerStub._window_stack + 1] = { widget = self.menu_container }
    end
    ui.menu = menu
    return ui, menu
end

-- 场景一：冷启动，runtime.ui 尚未登记，FileManager 实例存在但 menu 未就绪；
-- ReaderUI.instance 已在窗口栈且有 document。不得调用 showFiles，必须打开阅读器系统菜单。
local reader_ui, reader_menu = make_reader("ReaderMenu", true)
package.preload["apps/reader/readerui"] = function() return { instance = reader_ui } end
local fm_inst = { menu = nil }
local show_files_calls = 0
package.preload["apps/filemanager/filemanager"] = function()
    return {
        instance = fm_inst,
        showFiles = function(self)
            show_files_calls = show_files_calls + 1
            self.instance = { menu = { name = "FileManagerMenu", onShowMenu = function(m) m.menu_container = {} end } }
        end,
    }
end
UIManagerStub._window_stack = { { widget = reader_ui } }
runtime_ui = nil
local plugin = {}
api.openReaderMenuFromHome(plugin)
assert(show_files_calls == 0, "冷启动活动 ReaderUI 存在时不得调用 FileManager:showFiles 退出阅读，实际调用 " .. tostring(show_files_calls))
assert(reader_menu.shown == 1, "冷启动时未打开 ReaderUI 系统菜单，实际 " .. tostring(reader_menu.shown))
assert(plugin._last_home_menu == reader_menu, "未记录 ReaderUI 系统菜单")
assert(#toast_calls == 0, "成功打开系统菜单后不应弹出兜底提示")
assert(raise_calls == 0, "活动阅读器存在时不应 raise 首页")
assert(next_tick_calls >= 1, "菜单打开后未调度延迟进入层级")
print("review_fixes_round27_cold_start=PASS")

-- 场景二：ReaderUI.instance 已退出窗口栈（陈旧实例），仍应补建 FileManager 菜单宿主。
package.loaded["apps/reader/readerui"] = nil
package.loaded["apps/filemanager/filemanager"] = nil
local stale_reader = make_reader("ReaderMenu", false)
package.preload["apps/reader/readerui"] = function() return { instance = stale_reader } end
local fm_ready_menu = { name = "FileManagerMenu", shown = 0 }
function fm_ready_menu:onShowMenu()
    self.shown = self.shown + 1
    self.menu_container = { widget = "fm_menu_container" }
    UIManagerStub._window_stack[#UIManagerStub._window_stack + 1] = { widget = self.menu_container }
end
local fm_ready = { menu = fm_ready_menu }
show_files_calls = 0
package.preload["apps/filemanager/filemanager"] = function()
    return {
        instance = fm_inst,
        showFiles = function(self)
            show_files_calls = show_files_calls + 1
            self.instance = fm_ready
            UIManagerStub._window_stack[#UIManagerStub._window_stack + 1] = { widget = fm_ready }
        end,
    }
end
UIManagerStub._window_stack = { { widget = stale_reader } }
-- 让陈旧 ReaderUI 不在窗口栈：栈顶换成无关控件
UIManagerStub._window_stack = { { widget = { name = "HomeStub" } } }
runtime_ui = nil
toast_calls = {}
local plugin2 = {}
api.openReaderMenuFromHome(plugin2)
assert(show_files_calls == 1, "只有陈旧 off-stack ReaderUI 时应补建 FileManager 宿主")
assert(fm_ready_menu.shown == 1, "补建 FileManager 后未打开其系统菜单")
assert(plugin2._last_home_menu == fm_ready_menu, "未记录 FileManager 菜单")
print("review_fixes_round27_stale_reader=PASS")
LUA
[ "$?" -eq 0 ] || fail "第二十七轮冷启动系统管理运行态用例未通过"

case_finish
