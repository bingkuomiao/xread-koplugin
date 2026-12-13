-- xread.koplugin/xread/core/chapter_no.lua
-- 0.6.297：目录/首页/页尾/菜单栏共用的「章节号」唯一口径。
--
-- 背景（真机 0.6.295 反馈）：《姻缘宝典》读到第194话，目录左栏写「已读 196/458」。
-- 原因是两侧口径不同：
--   · 页尾、菜单栏中格、工具栏走 CatalogView.posLabel → 取标题里的「第N话/章」，正确；
--   · 目录左栏「已读 N/M」、首页 hero「已读 · 第 N 话」直接用列表下标（dur+1），
--     于是夹在中间的「停更通知 / 小剧场 / 请假条」这类无编号条目都被算成了章。
-- 这本书 458 条里有 5 条无编号，所以越往后偏得越多（pos 196 → 第194话，pos 458 → 第453话）。
--
-- 口径：**标题编号优先，取不到才回退列表下标**；总数同样取「最后一条的编号」，取不到用后端 total。
-- 只放纯函数，不 require KOReader 任何模块，便于 tests 直接跑。

local M = {}

-- 中文数字 → 阿拉伯数字（章节号用）。后端常返回「第一百二十一章」，
-- 比「第121章」宽一倍，会把标题和右侧「在读」挤出屏幕。
local CN_DIGITS = {
    ["零"] = 0, ["〇"] = 0, ["一"] = 1, ["二"] = 2, ["两"] = 2, ["三"] = 3, ["四"] = 4,
    ["五"] = 5, ["六"] = 6, ["七"] = 7, ["八"] = 8, ["九"] = 9,
}
local CN_UNITS = { ["十"] = 10, ["百"] = 100, ["千"] = 1000 }

function M.cnToNumber(s)
    local total, section, digit = 0, 0, 0
    local i = 1
    while i <= #s do
        -- 按 UTF-8 首字节判断字符长度（中文数字都是 3 字节）
        local b = s:byte(i)
        local len = (b < 0x80) and 1 or ((b < 0xE0) and 2 or ((b < 0xF0) and 3 or 4))
        local ch = s:sub(i, i + len - 1)
        i = i + len
        local d = CN_DIGITS[ch]
        if d then
            digit = d
        else
            local u = CN_UNITS[ch]
            if u then
                section = section + (digit == 0 and 1 or digit) * u
                digit = 0
            elseif ch == "万" then
                total = total + (section + digit) * 10000
                section, digit = 0, 0
            end
        end
    end
    return total + section + digit
end

-- 判断一节纯数字串是否已是阿拉伯数字（半角/全角）。不能用 [0-9０-９] 字节字符类：
-- Lua 按字节匹配，「四」「五」「九」的首字节落在全角数字的字节范围内会误判。
function M.isArabicDigits(s)
    if s == "" then return false end
    local i = 1
    while i <= #s do
        local b = s:byte(i)
        local len = (b < 0x80) and 1 or ((b < 0xE0) and 2 or ((b < 0xF0) and 3 or 4))
        local ch = s:sub(i, i + len - 1)
        i = i + len
        if not ((ch >= "0" and ch <= "9") or (ch >= "０" and ch <= "９")) then
            return false
        end
    end
    return true
end

-- 「第NN章」里的中文数字规范成阿拉伯数字；已是阿拉伯数字原样保留。
local function normalizeChapterNo(no)
    local inner = no:match("^第%s*(.-)%s*章$")
    if not inner or inner == "" then return no end
    local bare = inner:gsub("%s", "")
    if M.isArabicDigits(bare) then return no end
    local n = M.cnToNumber(bare)
    if n > 0 then return "第" .. tostring(n) .. "章" end
    return no
end

-- 把标题拆成「章节号 + 正文标题」。拆不出来就整段当标题（序章/番外/停更通知不硬塞编号）。
function M.split(text)
    local s = tostring(text or "")
    local no, rest = s:match("^(第%s*[0-9０-９一二三四五六七八九十百千零〇两万]+%s*章)(.-)$")
    if not no then return "", s end
    no = normalizeChapterNo(no)
    for _, sep in ipairs({ "：", ":", ".", "·", "-", "—", " " }) do
        if rest:sub(1, #sep) == sep then rest = rest:sub(#sep + 1) break end
    end
    rest = rest:match("^%s*(.-)$") or rest
    return no, rest
end

--- 取标题里的章号（阿拉伯数字）。取不到返回 nil。漫画的「话」同样算章号。
function M.number(text)
    local s = tostring(text or "")
    local no = M.split(s)
    if no ~= "" then
        return tonumber(no:match("第%s*(%d+)%s*章"))
    end
    -- 漫画标题形如「第334话2 交流会」：允许尾部紧跟其它字符
    return tonumber(s:match("第%s*([0-9０-９]+)%s*话"))
end

--- 当前章号 + 总数（标题编号优先，取不到回退列表下标 / 后端 total）。
-- @param chapters 章节表（可为 nil）
-- @param index 1-based 列表下标
-- @param total 后端 totalChapterNum 或章节条目数
function M.pos(chapters, index, total)
    index = tonumber(index) or 1
    total = tonumber(total) or (type(chapters) == "table" and #chapters) or 0
    local ch = type(chapters) == "table" and chapters[index] or nil
    local n = type(ch) == "table" and M.number(ch.title or ch.name) or nil
    local m = type(chapters) == "table" and M.total(chapters, total) or total
    return n or index, m
end

--- 总章数：最后一条可解析的编号。整本都没有编号时回退 total。
function M.total(chapters, total)
    total = tonumber(total) or 0
    if type(chapters) ~= "table" then return total end
    for i = #chapters, 1, -1 do
        local ch = chapters[i]
        local n = type(ch) == "table" and M.number(ch.title or ch.name) or nil
        if n and n > 0 then return n end
    end
    return total
end

--- 目录行/工具栏共用的「第N章 标题」文本（编号已归一化，无编号条目原样返回）。
function M.label(text)
    local s = tostring(text or "")
    if s == "" then return s end
    local no, rest = M.split(s)
    if no == "" then return s end
    if rest == "" then return no end
    return no .. " " .. rest
end

return M
