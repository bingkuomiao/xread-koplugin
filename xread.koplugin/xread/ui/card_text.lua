-- 卡片文字工具：UTF-8 逐字拆分、像素测宽、按宽度贪心折行。  从 dialog_card.lua 拆出的纯工具层，不依赖 Card 状态，也不画任何 widget，
-- 只回答「一段文字在给定字体/最大宽度下要折成哪几行」。布局核心在 dialog_card.lua:Card:_build() 里调用 wrapText 生成 TextWidget 行。 
-- 提示文案都很短，这里的按字符贪心折行足够，没必要引入复杂排版引擎。

local Safe = require("xread.core.err").scope("cardtext")
local TextWidget = require("ui/widget/textwidget")

local M = {}

--- 把 UTF-8 字符串拆成单字符数组（中文按 3 字节、emoji 按 4 字节处理）。
function M.utf8Chars(s)
    local out = {}
    local i, n = 1, #s
    while i <= n do
        local b = s:byte(i)
        local len = 1
        if b >= 0xF0 then len = 4
        elseif b >= 0xE0 then len = 3
        elseif b >= 0xC0 then len = 2 end
        out[#out + 1] = s:sub(i, i + len - 1)
        i = i + len
    end
    return out
end

--- 用 TextWidget 实测文本像素宽；失败时退回按字节数粗估（不会因测量异常而不折行）。
function M.measure(text, face, bold)
    local ok, w = Safe.safe(function()
        return TextWidget:new{ text = text, face = face, bold = bold }:getSize().w
    end)
    return ok and tonumber(w) or (tonumber(#text) or 0) * 10
end

--- 按最大宽度把文本折成行数组（保留空行；中文按整字折，不会切断 UTF-8）。
function M.wrapText(text, face, max_w)
    local lines = {}
    local paras = {}
    for para in (tostring(text or "") .. "\n"):gmatch("([^\n]*)\n") do
        paras[#paras + 1] = para
    end
    if #paras == 0 then paras = { "" } end
    for _i, para in ipairs(paras) do
        if para == "" then
            lines[#lines + 1] = ""
        else
            local cur = ""
            for _j, ch in ipairs(M.utf8Chars(para)) do
                local cand = cur .. ch
                if cur ~= "" and M.measure(cand, face) > max_w then
                    lines[#lines + 1] = cur
                    cur = ch
                else
                    cur = cand
                end
            end
            if cur ~= "" then lines[#lines + 1] = cur end
        end
    end
    return lines
end

return M
