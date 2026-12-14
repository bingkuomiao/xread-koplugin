-- xread/ui/menu_panel.lua
-- 0.6.232：菜单面板的「控件包 + 共通尺寸」。menus/cache.lua 与 menus/test.lua 各自
-- 抄了一整套 UI 控件 require（13–14 行）和同一段尺寸推导（8 行），8 行滑窗重复窗口
-- 有一半来自这里。收成一份后两个页面只取一次。
--
-- 只提供控件与尺寸，不接管页面结构：分组卡片、行高、标签列宽仍由页面自己决定。

local Screen = require("device").screen

local M = {}

--- 控件包：两个面板用到的并集（Button 只有缓存页用，测试页取到不用无副作用）。
function M.widgets()
    return require("ui/widget/verticalgroup"),
        require("ui/widget/horizontalgroup"),
        require("ui/widget/horizontalspan"),
        require("ui/widget/verticalspan"),
        require("ui/widget/container/framecontainer"),
        require("ui/widget/container/centercontainer"),
        require("ui/widget/container/leftcontainer"),
        require("ui/widget/container/rightcontainer"),
        require("ui/widget/container/inputcontainer"),
        require("ui/widget/textwidget"),
        require("ui/widget/textboxwidget"),
        require("ui/widget/button"),
        require("ui/widget/linewidget"),
        require("ui/gesturerange"),
        require("ui/font"),
        require("ffi/blitbuffer"),
        require("ui/geometry"),
        require("xread.xreadui.modal")
end

--- 共通尺寸：整屏宽铺满 + 18/16 双层内边距 + 行高随屏高。
function M.dims()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local W = sw
    local pad = Screen:scaleBySize(18)
    local inner_w = W - pad * 2
    local hpad = Screen:scaleBySize(16)
    local content_w = inner_w - 2 * hpad
    local row_h = math.max(Screen:scaleBySize(44),
        math.min(Screen:scaleBySize(58), math.floor(sh * 0.05)))
    return sw, sh, W, pad, inner_w, hpad, content_w, row_h
end

return M
