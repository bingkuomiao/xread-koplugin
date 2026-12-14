-- xread.koplugin/xread/reader/comic_layout.lua 漫画（CBZ）包内的「第几页 ↔ 第几话」映射。 
-- 为什么需要它：小说正文是拼出来的 HTML，crengine 会按 <h2> 生成原生 TOC， 于是「当前页 → 第几章」可以靠 TOC 二分。CBZ 走 mupdf（每张图一页），
-- 完全没有 TOC —— 于是： · 工具栏/底栏的章节名永远停在打开那一刻； · pageChapterIndex 返回 nil，SHARED.index 不再更新，目录页的「在读」
--     高亮和页尾章节名全错； · onEndOfBook 里 tonumber(doc_last) or 0 变成 0，续章把用户送回第 1 话
--     （真机反馈的「跳章异常：实际跳到第 1 话 / 第 8 话」）。  打包时图片按 `%04d_%04d.jpg`（全书章号_话内页号）命名，所以只要扫一遍
-- 条目名就能还原「每话多少页、起始页是第几页」，无需额外索引文件， 对历史遗留的「5 话一包」cbz 同样成立。

local Safe = require("xread.core.err").scope("comiclayout")
local M = {}

--- 从条目名里取全书章号：`0012_0003.jpg` → 12（兼容带目录前缀的包）
local function chapterOf(entry_path)
    local base = tostring(entry_path or ""):match("([^/\\]+)$") or tostring(entry_path or "")
    return tonumber(base:match("^(%d+)_%d+%.[%w]+$"))
end

--- 扫一个 CBZ，返回按页序排列的布局数组：
---   { { chapter=12, pages=18, start_page=1, end_page=18 }, { chapter=13, ... } }
--- 页号是 1 基的「本包内第几页」，与 mupdf 的页码一致。
--- @return table|nil 不是漫画包 / 打不开 / 没有可识别条目时返回 nil
function M.build(path)
    if type(path) ~= "string" or path == "" then return nil end
    local ok_a, Archiver = Safe.probe(require, "ffi/archiver")
    if not ok_a or not Archiver then return nil end
    local arc = Archiver.Reader:new()
    local ok_open, opened = Safe.safe(function() return arc:open(path) end)
    if not ok_open or not opened then return nil end
    local layout, by_ch = {}, {}
    local ok_iter = Safe.safe(function()
        for e in arc:iterate() do
            if e.mode == "file" then
                local ch = chapterOf(e.path)
                if ch then
                    local rec = by_ch[ch]
                    if not rec then
                        rec = { chapter = ch, pages = 0 }
                        by_ch[ch] = rec
                        layout[#layout + 1] = rec
                    end
                    rec.pages = rec.pages + 1
                end
            end
        end
    end)
    Safe.safe(function() arc:close(true) end)
    if not ok_iter or #layout == 0 then return nil end
    local page = 1
    for _i, rec in ipairs(layout) do
        rec.start_page = page
        rec.end_page = page + rec.pages - 1
        page = page + rec.pages
    end
    return layout
end

--- 当前页落在哪一话。返回 chapter / in_page（话内 1 基）/ in_pages。
--- @return table|nil { chapter=, in_page=, in_pages=, start_page=, end_page= }
function M.at(layout, pageno)
    if type(layout) ~= "table" or #layout == 0 then return nil end
    pageno = tonumber(pageno) or 1
    -- 二分：最后一个 start_page <= pageno
    local lo, hi, hit = 1, #layout, nil
    while lo <= hi do
        local mid = math.floor((lo + hi) / 2)
        if (tonumber(layout[mid].start_page) or 0) <= pageno then
            hit = mid
            lo = mid + 1
        else
            hi = mid - 1
        end
    end
    if not hit then hit = 1 end
    local rec = layout[hit]
    local in_page = pageno - rec.start_page + 1
    if in_page < 1 then in_page = 1 end
    if in_page > rec.pages then in_page = rec.pages end
    return {
        chapter = rec.chapter,
        in_page = in_page,
        in_pages = rec.pages,
        start_page = rec.start_page,
        end_page = rec.end_page,
    }
end

--- 某一话在本包里的页范围。不在包内返回 nil。
function M.rangeOf(layout, chapter)
    if type(layout) ~= "table" then return nil end
    for _i, rec in ipairs(layout) do
        if rec.chapter == chapter then return rec.start_page, rec.end_page, rec.pages end
    end
    return nil
end

--- 本包覆盖的章节范围（升序）。
function M.chapterRange(layout)
    if type(layout) ~= "table" or #layout == 0 then return nil end
    return layout[1].chapter, layout[#layout].chapter
end

--- 调试用：把布局压成一行字（日志里看包内容）
function M.describe(layout)
    if type(layout) ~= "table" or #layout == 0 then return "none" end
    local parts = {}
    for _i, rec in ipairs(layout) do
        parts[#parts + 1] = string.format("%d(%dp)", rec.chapter, rec.pages)
    end
    return table.concat(parts, ",")
end

return M
