-- xread 纯函数工具：跨模块共享、无副作用的字符串/表处理。
-- 这里只放"逐字一致"的公共实现，不依赖任何 KOReader widget / UI 模块，
-- 便于在 mock 环境里单独验证。
--
-- 收敛来源（原本各文件各写一份）：
--   hash          meta_cache / chapter_cache / main.bookCacheStem 共 3 份（DJB2）
--   safeFileName  main / book_export 共 2 份
--   sanitizeJson  updater / client 共 2 份
local M = {}

--- DJB2 字符串散列，返回 8 位小写十六进制。
--- 用于缓存键 / 文件名指纹；同名不同 URL 的书互不干扰。
function M.hash(s)
    local h = 5381
    s = tostring(s or "")
    for i = 1, #s do
        h = (h * 33 + s:byte(i)) % 4294967296
    end
    return string.format("%08x", h)
end

--- 把书名 sanitize 成安全文件名主干：非法字符替换为下划线，最长 80 字节。
function M.safeFileName(name)
    local s = tostring(name or "book"):gsub("[%/\\:%*%?\"<>|]", "_")
    if #s > 80 then s = s:sub(1, 80) end
    return s
end

--- 书架数据指纹：用来判断「这批书和上次画的是不是同一份」。
--- 只取会影响书卡显示的字段（URL/章节进度/更新时间），48 本拼串 < 10KB，
--- 比为了复用一个 view 去解整个 JSON 便宜几个数量级。
function M.booksSignature(books, page, covers)
    local parts = {}
    for i, b in ipairs(books or {}) do
        parts[#parts + 1] = tostring(b.bookUrl or b.name or i) .. ":"
            .. tostring(b.durChapterIndex or 0) .. ":"
            .. tostring(b.durChapterTime or 0) .. ":"
            .. tostring(b.latestChapterTitle or "") .. ":"
            .. tostring(covers and covers[b] or covers and covers[b.bookUrl] or "")
    end
    return tostring(page or 1) .. "|" .. M.hash(table.concat(parts, ";"))
end

--- 原地移除 table 里的 function 值（JSON 解码出的 null 哨兵等），递归处理子表。
--- 返回同一个 table，方便调用点直接接收结果；忽略返回值也安全。
function M.sanitizeJson(t)
    if type(t) ~= "table" then return t end
    for k, v in pairs(t) do
        if type(v) == "function" then
            t[k] = nil
        elseif type(v) == "table" then
            M.sanitizeJson(v)
        end
    end
    return t
end

return M
