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
-- 0.7.17：全角数字统一转半角。Lua 的 %d 与 tonumber 只认 ASCII，而「第１２３章」在
-- 网文标题里是真实写法：字符类认全角、取号处的 %d 不认，于是取不到号 → pos/total 回退
-- 下标，目录「共 N 章」和左栏章号对不上。按字面串逐个替换，绝不写 [０-９] 字节字符类：
-- Lua 模式按字节匹配，那会把三字节字符劈开，还会误伤含 0x90-0x99 续字节的汉字。
local FULL_DIGITS = { "０", "１", "２", "３", "４", "５", "６", "７", "８", "９" }
local function toHalf(s)
    -- 0.7.34：全角数字在 UTF-8 里以 EF BC 开头；普通标题没有则直接返回，
    -- 避免每次解析章号都做 10 次全角字符 find（目录/页尾/首页热路径高频调用）。
    if not s:find("\239\188", 1, true) then return s end
    local out = s
    for i = 1, 10 do
        local d = FULL_DIGITS[i]
        if out:find(d, 1, true) then
            out = out:gsub(d, tostring(i - 1))
        end
    end
    return out
end
-- 0.8.211：逐 UTF-8 整字符解析章节号，绝不写 [0-9一二...] 字节字符类：
-- 字节类会命中首/续字节都落在集合内的普通汉字（如「中/重/人」），把「第一中章」误拆成「第1章」。
local function next_char(s, i)
    local b = s:byte(i)
    if not b then return nil, i end
    local len = (b < 0x80) and 1 or ((b < 0xE0) and 2 or ((b < 0xF0) and 3 or 4))
    return s:sub(i, i + len - 1), i + len
end
local function skip_space(s, i)
    while true do
        local b = s:byte(i)
        if b and (b == 32 or (b >= 9 and b <= 13)) then i = i + 1 else return i end
    end
end
local function is_cn_num_char(ch)
    return ch ~= nil and (CN_DIGITS[ch] ~= nil or CN_UNITS[ch] ~= nil or ch == "万")
end
local function is_num_char(ch)
    return ch ~= nil and ((ch >= "0" and ch <= "9") or is_cn_num_char(ch))
end
-- 解析「数字串+单位」，成功返回原始数字串与单位后的字节位置；cn_only 供中文「话」分支使用。
local function parse_number(s, start_i, unit, cn_only)
    local i = skip_space(s, start_i)
    local num_start = i
    while true do
        local ch, ni = next_char(s, i)
        local ok = is_num_char(ch) and (not cn_only or is_cn_num_char(ch))
        if not ok then break end
        i = ni
    end
    if i == num_start then return nil end
    local num_raw = s:sub(num_start, i - 1)
    i = skip_space(s, i)
    local ch, ni = next_char(s, i)
    if ch ~= unit then return nil end
    return num_raw, ni
end
-- 把已转半角的标题拆成「章节号 + 正文标题」。
-- 0.7.34：number() 原来先 toHalf 再调 split() 又 toHalf 一遍，拆出内部版本避免重复转换。
local function splitHalf(s)
    local ch, after_di = next_char(s, 1)
    if ch ~= "第" then return "", s end
    local _num, end_i = parse_number(s, after_di, "章", false)
    if not end_i then return "", s end
    local no = normalizeChapterNo(s:sub(1, end_i - 1))
    local rest = s:sub(end_i)
    for _, sep in ipairs({ "：", ":", ".", "·", "-", "—", " " }) do
        if rest:sub(1, #sep) == sep then rest = rest:sub(#sep + 1) break end
    end
    rest = rest:match("^%s*(.-)$") or rest
    return no, rest
end
-- 把标题拆成「章节号 + 正文标题」。拆不出来就整段当标题（序章/番外/停更通知不硬塞编号）。
-- 0.7.17：入口先转半角，所以字符类里不再需要 ０-９（少一段字节集，也少一次误判机会）。
function M.split(text)
    local s = toHalf(tostring(text or ""))
    return splitHalf(s)
end
--- 取标题里的章号（阿拉伯数字）。取不到返回 nil。漫画的「话」同样算章号。
function M.number(text)
    local s = toHalf(tostring(text or ""))
    local no = splitHalf(s)
    if no ~= "" then
        return tonumber(no:match("第%s*(%d+)%s*章"))
    end
    -- 漫画标题形如「第334话2 交流会」：允许尾部紧跟其它字符
    local issue = s:match("第%s*([0-9]+)%s*话")
    if issue then return tonumber(issue) end
    -- 0.7.17：「第三百三十四话」原来完全不认（话号只认阿拉伯数字），整本回退下标。
    -- 与章号共用 cnToNumber，两条分支口径一致；0.8.211 改为逐 UTF-8 字符匹配，避免字节类误吞汉字。
    local pos = 1
    while true do
        local p = s:find("第", pos, true)
        if not p then break end
        local cn = parse_number(s, p + #"第", "话", true)
        if cn then
            local n = M.cnToNumber(cn)
            if n > 0 then return n end
            return nil
        end
        pos = p + #"第"
    end
    return nil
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
--- posFromDur：dur（0-based 进度下标）→ 标题口径章号，供书架进度落盘。
-- 纯函数、不抛错：chapters 缺失或异常时返回 nil，调用方据此跳过落盘。
-- 0-based 与 1-based 的换算只在这里出现一次，避免各调用点各自 +1 加错。
-- @return no（标题口径章号，取不到为 nil）, tot（总章数，取不到为 nil）
function M.posFromDur(chapters, dur_index, total)
    local zero = tonumber(dur_index)
    if not zero or type(chapters) ~= "table" or #chapters == 0 then return nil end
    local no, tot = M.pos(chapters, zero + 1, total)
    return tonumber(no), tonumber(tot)
end
-- 0.7.34：目录/页尾/工具栏每次 pos() 都会调 total() 倒扫章节目录；同一 chapters
-- 表在渲染热路径里反复传入，按弱键缓存结果，只在长度或最后一条标题变化时重算。
-- 整本都无可解析编号时 found=nil，仍按调用方传入的兜底 total 返回，不把兜底值缓存死。
local total_cache = setmetatable({}, { __mode = "k" })
--- 总章数：最后一条可解析的编号。整本都没有编号时回退 total。
function M.total(chapters, total)
    total = tonumber(total) or 0
    if type(chapters) ~= "table" then return total end
    local n = #chapters
    if n == 0 then return total end
    local last = chapters[n]
    local last_title = type(last) == "table" and tostring(last.title or last.name or "") or ""
    local hit = total_cache[chapters]
    if hit and hit.n == n and hit.last_title == last_title then
        return hit.found or total
    end
    local found
    for i = n, 1, -1 do
        local ch = chapters[i]
        local no = type(ch) == "table" and M.number(ch.title or ch.name) or nil
        if no and no > 0 then found = no break end
    end
    total_cache[chapters] = { n = n, last_title = last_title, found = found }
    return found or total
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
