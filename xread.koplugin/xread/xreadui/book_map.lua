-- xread/xreadui/book_map.lua
-- 0.6.249：从 main.lua 的 XRead:_toMiuiBooks 下沉出来的纯数据映射。
-- 只做「xread 书本契约 → miui FullShelfView.books 契约」，不持有状态、不碰 UI。
local _ = require("gettext")

local M = {}

function M.toShelfBooks(books, cover_paths)
    local out = {}
    for i, book in ipairs(books) do
        local total = tonumber(book.totalChapterNum) or 0
        local dur = tonumber(book.durChapterIndex) or 0
        local progress = 0
        if total > 0 and dur > 0 then
            progress = math.floor(dur / total * 100 + .5)
            if progress > 100 then progress = 100 end
        end
        out[i] = {
            title = book.name or _("未命名"),
            author = book.author or "",
            cover_path = cover_paths[book],
            progress = progress,
            bookId = tostring(book.bookUrl or ""),
            _xread_book = book,
        }
    end
    return out
end

return M
