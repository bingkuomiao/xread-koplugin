-- 共享 UI 原语：尺寸换算、数值夹取、圆角填充、标题折行。
-- 书架 / 目录 / 统计 / 快捷面板原来各存一份实现（4 份 scaled、2 份 wrapTitle、
-- 2 份 fillRound），这里收敛为唯一来源，改一处即全部生效。
-- 0.6.277：原 clamp 转发已删，唯一实现在 xread/core/metrics.lua（别再包一层，包一层就又成两份入口）。
local Safe = require("xread.core.err").scope("uikit")
local Blitbuffer = require("ffi/blitbuffer")
local Screen = require("device").screen
local RenderText = require("ui/rendertext")
local util = require("util")
local M = {}
-- 按屏幕缩放，四舍五入到整像素
function M.scaled(px)
    return math.floor(px * (Screen:scaleBySize(1000) / 1000) + 0.5)
end
-- 标题测量不依赖 TextWidget 静态补丁：直接量 UTF-8 文本宽度，异常时按字号粗估。
local function text_width(text, face)
    local ok, size = Safe.safe(function()
        return RenderText:sizeUtf8Text(0, Screen:getWidth(), face, tostring(text), false, false)
    end)
    if ok and size then return math.floor(size.x) end
    local n_ascii, n_wide = 0, 0
    for _, ch in ipairs(util.splitToChars(tostring(text))) do
        if #ch > 1 then n_wide = n_wide + 1 else n_ascii = n_ascii + 1 end
    end
    return math.floor((n_wide + n_ascii * 0.55) * (face and face.size or 14))
end
-- 圆角矩形填充：按色深选 8bit / RGB32 接口
function M.fill_round(bb, x, y, w, h, color, r)
    if w <= 0 or h <= 0 then return end
    local fn = Blitbuffer.isColor8(color) and bb.paintRoundedRect or bb.paintRoundedRectRGB32
    fn(bb, x, y, w, h, color, r or 0)
end
-- 按字符宽度折成最多两行；第二行仍超宽时截断并补省略号。
-- 返回 line1, line2（可能为空串）。
function M.wrap_title(text, face, width)
    local chars = util.splitToChars(text or "")
    local lines, cur = {}, ""
    local overflow = false
    for _i, ch in ipairs(chars) do
        local test = cur .. ch
        if cur == "" or text_width(test, face) <= width then
            cur = test
        else
            lines[#lines + 1] = cur
            cur = ch
            if #lines == 2 then
                overflow = true
                break
            end
        end
    end
    if #lines < 2 then
        lines[#lines + 1] = cur
    end
    if overflow and lines[2] then
        local second = util.splitToChars(lines[2])
        while #second > 0
            and text_width(table.concat(second) .. "…", face) > width do
            table.remove(second)
        end
        lines[2] = table.concat(second) .. "…"
    end
    return lines[1] or "", lines[2] or ""
end
-- 递归释放一棵 widget 树。
-- KOReader 的 UIManager:close() 只会给「被关的那个顶层 widget」发 CloseWidget，
-- 不会遍历它的子控件；而 ImageWidget 解码出来的 Blitbuffer 是挂在子控件上的，
-- 所以「关掉旧视图 + 建新视图」这种最普通的刷新会一直泄漏封面内存。
-- 必须在确定不会再 paintTo 之后调用（close 之后、或重建时替换 self[1] 之前）。
function M.release_tree(widget)
    if not widget or widget == M then return end
    if type(widget.free) == "function" then
        Safe.safe(widget.free, widget)
    end
end
return M
