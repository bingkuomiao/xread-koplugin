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
--- 0.6.265（问题归档 #4）：体积按量级换算成可读单位。
--- 规则：< 1K 显示 B；< 1M 显示 K；< 1G 显示 M；再大显示 G。保留 1 位小数，
--- 但整数结果不带 ".0"（146 KB / 1.2 MB / 3.4 GB）。
function M.humanSize(bytes)
    local n = tonumber(bytes)
    if not n or n < 0 then return "0 B" end
    local function fmt(v, unit)
        local rounded = math.floor(v * 10 + 0.5) / 10
        if rounded == math.floor(rounded) then
            return string.format("%d %s", math.floor(rounded), unit)
        end
        return string.format("%.1f %s", rounded, unit)
    end
    if n < 1024 then return string.format("%d B", math.floor(n)) end
    if n < 1024 * 1024 then return fmt(n / 1024, "KB") end
    if n < 1024 * 1024 * 1024 then return fmt(n / (1024 * 1024), "MB") end
    return fmt(n / (1024 * 1024 * 1024), "GB")
end
function M.hash(s)
    local h = 5381
    s = tostring(s or "")
    for i = 1, #s do
        h = (h * 33 + s:byte(i)) % 4294967296
    end
    return string.format("%08x", h)
end
--- 32 位 DJB2 只有 4G 空间，书多/书源多时理论上会撞；撞了就是「A 书读到 B 书缓存」。
--- 这里拼成 16 位十六进制，并且**只吃 bookUrl**（不吃书名），
--- 所以「同一本书改名」不会换目录/换文件名，不再产生孤儿缓存（D19 的第二半）。
--- 乘法常量取小（33 / 131），双精度下 h*131 最大 ~5.6e11，远小于 2^53，不丢位。
function M.hash64(s)
    s = tostring(s or "")
    local h1, h2 = 5381, 7919
    for i = 1, #s do
        local b = s:byte(i)
        h1 = (h1 * 33 + b) % 4294967296
        h2 = (h2 * 131 + b) % 4294967296
    end
    return string.format("%08x%08x", h1, h2)
end
--- 把书名 sanitize 成安全文件名主干：非法字符替换为下划线，最长 80 字节。
--- 截断时避开 UTF-8 多字节续字节，避免长中文书名被截在字符中间生成非法文件名。
local function utf8_prefix(s, max_bytes)
    if #s <= max_bytes then return s end
    local cut = max_bytes
    while cut > 0 do
        local b = s:byte(cut + 1)
        if not b or b < 0x80 or b > 0xBF then break end
        cut = cut - 1
    end
    return s:sub(1, cut)
end
M.utf8_prefix = utf8_prefix
function M.safeFileName(name)
    local s = tostring(name or "book"):gsub("[%/\\:%*%?\"<>|]", "_")
    if #s > 80 then s = utf8_prefix(s, 80) end
    return s
end
--- 判断一段「正文文本」是不是漫画图片占位（"[图 1] [图 2] …"）。
-- 纯文本后只剩一串 "[图 N]"。这段文本一旦写进章节缓存，openAtChapter 就会认为
-- 「本章已有正文」而跳过「数图片判漫画」，漫画被当小说渲染成一整屏 [图 N]，
-- 而且缓存不清就永远坏下去 —— 用户看到的就是「有时有图、有时一直等也没有图」。
-- 判定：占位标记 >= 2 个，且去掉标记后剩下的文字很少（< 300 字节，约 100 汉字）。
-- 小说里夹 1~2 张插图时正文仍很长，不会误伤。
function M.is_comic_placeholder(text)
    if type(text) ~= "string" or text == "" then return false end
    local s = text
    if #s > 60000 then
        -- 边界可能落在多字节字符或「[图 N]」标记中：优先延伸到下一个换行，否则按 UTF-8 边界截断
        local nl = s:find("\n", 60000, true)
        if nl and nl <= 60064 then s = s:sub(1, nl) else s = utf8_prefix(s, 60000) end
    end
    local n = 0
    local rest = s:gsub("%[图%s*%d+%]", function()
        n = n + 1
        return ""
    end)
    if n < 2 then return false end
    rest = rest:gsub("%s+", "")
    return #rest < 300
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
--- 从 index 出发，沿 dir 方向找第一个「可读」章节下标，跳过卷标题节点。
-- 后端目录会夹带 isVolume=true 的卷标题（如「第一卷 紫霞宗」），它没有正文 URL，
-- 直接翻到它会 openAtChapter 取空正文 → 弹「没有获取到正文」。跨章换章必须先跳过。
-- @param chapters 章节数组（1 基）
-- @param index    起始下标（1 基）
-- @param dir      +1 往后 / -1 往前；0 或 nil 表示「就地」（index 本身可读就返回它）
-- @return 可读章节下标；越界返回 nil
--- 统一读取章节正文 URL（后端字段兼容 url / chapterUrl，空串视为无）。
function M.chapterUrl(c)
    if type(c) ~= "table" then return nil end
    local u = c.url
    if type(u) ~= "string" or u == "" then u = c.chapterUrl end
    return (type(u) == "string" and u ~= "") and u or nil
end
--- 判断一个目录节点是否为「卷标题」（无正文，需跳过）。
-- isChapter=false，有的只给 type="volume"；目录里「第一卷 紫霄宫」「卷二」这类
-- 被当正文打开就会取空。只要命中任一卷标记且自身无正文 URL，即认定为卷节点。
function M.isVolumeNode(c)
    if type(c) ~= "table" then return false end
    -- 有正文 URL 的一律是可读章节，不被任何卷标记误伤
    local has_url = M.chapterUrl(c) ~= nil
    if has_url then return false end
    -- 0.6.260：既没有 url、又连标题都没有的节点，不管后端给没给卷标记都不可读。
    -- 实测目录里夹着这种空节点（第 477 项就是），跳过去只能永远停在占位正文，
    -- 页脚显示「正文」、翻页被当成书尾吞掉。
    if tostring(c.title or c.name or ""):gsub("%s", "") == "" then return true end
    if c.isVolume == true or c.is_directory == true or c.isDirectory == true then
        return true
    end
    if c.type == "volume" or c.type == "vol" or c.nodeType == "volume" then
        return true
    end
    -- 后端明确标记为「非章节」的节点
    if c.isChapter == false or c.is_chapter == false then return true end
    return false
end
function M.resolveReadableIndex(chapters, index, dir)
    if type(chapters) ~= "table" or #chapters == 0 then return nil end
    dir = dir or 0
    local i = tonumber(index) or 1
    local n = #chapters
    if i < 1 then i = 1 end
    if i > n then i = n end
    local step = (dir < 0) and -1 or 1
    -- 最多扫 n 次，避免全是卷节点时死循环
    for _ = 1, n do
        local c = chapters[i]
        if not M.isVolumeNode(c) then return i end
        i = i + step
        if i < 1 or i > n then return nil end
    end
    return nil
end
--- 统一秒/毫秒时间戳口径：<1e12 视为秒并转毫秒；<=0 保持 0。
function M.toMillis(v)
    v = tonumber(v) or 0
    if v > 0 and v < 1e12 then v = v * 1000 end
    return v
end
function M.toSeconds(v)
    local ms = M.toMillis(v)
    return ms > 0 and math.floor(ms / 1000) or 0
end
function M.normTime(v)
    return M.toMillis(v)
end
--- 阅读时间统一格式化；today_prefix 由调用方传入 gettext 文案。
function M.formatReadingTime(v, now_sec, today_prefix)
    local sec = M.toSeconds(v)
    if sec <= 0 then return "" end
    local now = tonumber(now_sec) or os.time()
    local hour = os.date("%H:%M", sec)
    if os.date("%Y%m%d", sec) == os.date("%Y%m%d", now) then
        return tostring(today_prefix or "今天 ") .. hour
    end
    return os.date("%m月%d日 ", sec) .. hour
end
function M.nowMs()
    return os.time() * 1000
end
local HTML_ESCAPE = { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;" }
local function htmlEscape(s)
    return (tostring(s or ""):gsub("[&<>]", HTML_ESCAPE))
end
local function visibleTextLen(html)
    local s = tostring(html or ""):lower()
    s = s:gsub("<script.-</%s*script", " ")
    s = s:gsub("<style.-</%s*style", " ")
    s = s:gsub("<!%-%-.-%-%->", " ")
    s = s:gsub("<[^>]*>", " ")
    s = s:gsub("&nbsp;", " "):gsub("&#%d+;", " "):gsub("&%a+;", " ")
    s = s:gsub("%s+", "")
    return #s
end
local COMIC_TEXT_MAX = 150
local function looksLikeComic(html, urls)
    if type(urls) ~= "table" or #urls < 2 then return false end
    return visibleTextLen(html) < COMIC_TEXT_MAX
end

M.htmlEscape, M.visibleTextLen, M.looksLikeComic = htmlEscape, visibleTextLen, looksLikeComic
return M
