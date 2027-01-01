#!/bin/bash
# TC-372 0.8.153 返回首页后立即点击防护（IconButton.image.dimen=nil / 下层 FileManager 漏事件）
# 真机根因：从正文点首页返回后，FileManager 作为底层被重新创建，其 TitleBar 的 IconButton
#   尚未 paint，image.dimen 为 nil；点击事件落到下层按钮时 UIManager:widgetInvert 访问
#   widget.dimen.w 崩溃（frontend/ui/uimanager.lua:1423）。
# 契约：① UIManager.widgetInvert 对 widget.dimen=nil 安全跳过；② 返回首页压住原生
#   FileManager 时禁用其标题栏按钮 flash，并在下一 tick 再确认首页位于 FileManager 之上。
CASE_ID="372_08153_home_return_click_guard"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-372 0.8.153 返回首页后立即点击防护"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os
from pathlib import Path
import xread_contract as C
plugin = Path(os.environ["PLUGIN_SRC"])
main = C.read_text("main", plugin)
close = C.read_text("quick/close", plugin)
checks_main = [
    ("widgetInvert 防护函数", "local function installWidgetInvertGuard()" in main),
    ("幂等标记", 'rawget(UIManager, "_xread_widget_invert_guarded")' in main),
    ("读取 dimen 宽高", "local dw = type(dimen) == \"table\" and dimen.w or nil" in main
        and "local dh = type(dimen) == \"table\" and dimen.h or nil" in main),
    ("缺 dimen 安全返回", "if (not w and not dw) or (not h and not dh) then" in main),
    ("插件初始化安装", "guard(function() installWidgetInvertGuard() end)" in main),
]
for name, ok in checks_main:
    assert ok, "入口模块缺少契约：" + name
checks_close = [
    ("FileManager 标题栏按钮禁 flash", "local function protectFmBase(fm)" in close
        and "b.allow_flash = false" in close),
    ("复用/新建 FM 均保护", close.count("protectFmBase(FM.instance)") >= 2),
    ("首页重新压到 FM 上方", "local function reassertHomeAboveFm(view)" in close
        and "guard(function() reassertHomeAboveFm(view) end)" in close),
    ("下一 tick 再确认层级", "Timer.next_tick(function() reassertHomeAboveFm(view) end, Timer.app_scope())" in close),
]
for name, ok in checks_close:
    assert ok, "close.lua 缺少契约：" + name
print("08153_home_return_click_static=PASS")
PY
[ "$?" -eq 0 ] || fail "0.8.153 返回首页点击防护静态契约未通过"

export XREAD_MAIN_LUA="$(xread_src main)"
export XREAD_QUICK_CLOSE_LUA="$(xread_src quick/close)"
TMPLUA=$(mktemp /tmp/xread_372_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
local K = os.getenv("KOREADER_DIR")
package.path = os.getenv("XREAD_LUA_PATH") .. "/?.lua;"
    .. K .. "/lib/koreader/common/?.lua;" .. K .. "/lib/koreader/?.lua;" .. package.path
package.cpath = K .. "/lib/koreader/?.so;" .. K .. "/lib/koreader/libs/?.so;" .. package.cpath
local function fail(msg) io.write("FAIL: " .. msg .. "\n"); os.exit(1) end
local function eq(a, b, msg)
    if a ~= b then fail(string.format("%s（实际 %s，期望 %s）", msg, tostring(a), tostring(b))) end
end
local function read(path)
    local f = assert(io.open(path, "rb")); local s = f:read("*a"); f:close(); return s
end

-- ① 从生产入口模块抽取 installWidgetInvertGuard，真实执行缺 dimen 的 widgetInvert 路径。
local main_src = read(os.getenv("XREAD_MAIN_LUA"))
local s1 = main_src:find("local function installWidgetInvertGuard%(%)", 1)
local e1 = main_src:find("local XRead = WidgetContainer:extend", s1 or 1, true)
assert(s1 and e1, "入口模块中未找到 widgetInvert 防护函数")
local calls, warns = 0, {}
local UIManager = {}
UIManager.widgetInvert = function(self, widget, x, y, w, h)
    calls = calls + 1
    return w or widget.dimen.w, h or widget.dimen.h
end
local logger = { warn = function(msg) warns[#warns + 1] = msg end }
local env = setmetatable({
    UIManager = UIManager, logger = logger,
    rawget = rawget, rawset = rawset, type = type, tostring = tostring,
}, { __index = _G })
local installWidgetInvertGuard = assert(load(main_src:sub(s1, e1 - 1) .. " return installWidgetInvertGuard",
    "main_guard", "t", env))()
assert(installWidgetInvertGuard() == true, "首次安装 widgetInvert 防护应成功")
assert(installWidgetInvertGuard() == false, "重复安装应幂等")
local ok0 = pcall(UIManager.widgetInvert, UIManager, nil, 0, 0)
assert(ok0, "widget=nil 不应抛错")
eq(calls, 0, "widget=nil 不应进入原 widgetInvert")
-- 真机崩溃形态：IconButton 未 paint，image.dimen == nil。
local icon_image = { name = "icon_image" }
local ok1, r1 = pcall(UIManager.widgetInvert, UIManager, icon_image, 10, 20)
assert(ok1, "image.dimen=nil 时 widgetInvert 仍抛错：" .. tostring(r1))
eq(r1, nil, "缺 dimen 应安全跳过")
eq(calls, 0, "缺 dimen 不应调用原 invertRect")
assert(#warns >= 1 and tostring(warns[#warns]):find("WidgetInvertGuard", 1, true),
    "缺 dimen 跳过时应输出 WidgetInvertGuard 日志")
-- 已绘制控件保持原行为。
local ok2, w2, h2 = pcall(UIManager.widgetInvert, UIManager, { dimen = { w = 32, h = 40 } }, 10, 20)
assert(ok2, "已绘制控件 widgetInvert 不应失败")
eq(calls, 1, "已绘制控件应调用原 widgetInvert")
eq(w2, 32, "原宽高应透传"); eq(h2, 40, "原宽高应透传")
-- 调用方显式给出 w/h 时，即使 widget 无 dimen 也沿用原逻辑。
local ok3, w3, h3 = pcall(UIManager.widgetInvert, UIManager, {}, 10, 20, 16, 18)
assert(ok3, "显式 w/h 的 widgetInvert 不应失败")
eq(calls, 2, "显式 w/h 应调用原 widgetInvert")
eq(w3, 16, "显式宽应透传"); eq(h3, 18, "显式高应透传")

-- ② 从生产 close.lua 抽取 protectFmBase / reassertHomeAboveFm，验证 FM 标题栏防闪与层级纠正。
local close_src = read(os.getenv("XREAD_QUICK_CLOSE_LUA"))
local s2 = close_src:find("local function protectFmBase%(fm%)", 1)
local e2 = close_src:find("local function ensureFileManagerBase%(ui, file%)", s2 or 1)
assert(s2 and e2, "close.lua 中未找到 FM 防护函数")
local env2 = setmetatable({}, { __index = _G })
local protectFmBase = assert(load(close_src:sub(s2, e2 - 1) .. " return protectFmBase",
    "close_protect", "t", env2))()
local fm = { title_bar = { left_button = { allow_flash = true }, right_button = { allow_flash = true } } }
protectFmBase(fm)
eq(fm._xread_flash_guard, true, "FM 防闪标记应写入")
eq(fm.title_bar.left_button.allow_flash, false, "FM 左标题按钮应禁 flash")
eq(fm.title_bar.right_button.allow_flash, false, "FM 右标题按钮应禁 flash")
protectFmBase({ title_bar = nil })

local s3 = close_src:find("local function reassertHomeAboveFm%(view%)", 1)
local e3 = close_src:find("local function ensureFileManagerBase%(ui, file%)", s3 or 1)
assert(s3 and e3, "close.lua 中未找到 reassertHomeAboveFm")
local stack = { { widget = fm }, { widget = nil } }
local home = { _miu_closed = false, raise_window = function(self, skip)
    for i, win in ipairs(stack) do if win.widget == self then table.remove(stack, i); break end end
    stack[#stack + 1] = { widget = self }
    return true
end }
stack[2].widget = home
-- 模拟 FM 被异步重新 show 到首页上方。
local fm2 = { instance = fm }
local env3 = setmetatable({
    UIManager = {
        _window_stack = stack,
        isWidgetShown = function(_, w) return true end,
    },
    guard = function(fn, ...) return fn(...) end,
    require = function(name)
        if name == "apps/filemanager/filemanager" then return fm2 end
        error("unexpected require: " .. tostring(name))
    end,
}, { __index = _G })
local reassert = assert(load(close_src:sub(s3, e3 - 1) .. " return reassertHomeAboveFm",
    "close_reassert", "t", env3))()
eq(stack[#stack].widget, home, "初始应保持首页在栈顶")
-- 交换为 FM 在栈顶模拟漏事件场景。
stack = { { widget = home }, { widget = fm } }
env3.UIManager._window_stack = stack
-- raise_window 重新读取 env3 栈时需与局部 stack 同步；将栈移到 UIManager 内供函数直接访问。
home.raise_window = function(self, skip)
    local st = env3.UIManager._window_stack
    for i, win in ipairs(st) do if win.widget == self then table.remove(st, i); break end end
    st[#st + 1] = { widget = self }
    return true
end
reassert(home)
eq(stack[#stack].widget, home, "FM 位于首页上方时应把首页重新压回顶部")

io.write("TC372 UNIT PASS\n")
LUA

KOREADER_DIR=/opt/koreader XREAD_LUA_PATH="$PLUGIN_SRC" \
    /opt/koreader/lib/koreader/luajit "$TMPLUA" >"$RUN_DIR/372_unit.log" 2>&1
rc=$?
cat "$RUN_DIR/372_unit.log" >>"$EMU_LOG" 2>/dev/null || true
rm -f "$TMPLUA"
[ $rc -eq 0 ] || fail "TC-372 返回首页点击防护单测失败（见 372_unit.log）"
grep -q "TC372 UNIT PASS" "$RUN_DIR/372_unit.log" || fail "TC-372 单测未输出 TC372 UNIT PASS"

case_finish
