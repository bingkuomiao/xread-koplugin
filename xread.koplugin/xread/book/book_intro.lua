-- xread/book/book_intro.lua
-- 0.6.272：书籍简介补全。
--
-- 背景：书架/首页的简介只有一个来源 —— 后端 getBookshelf 里的 intro 字段。
-- 有的书源（实测「天下书盟」fbook.net）抓取时既不写 intro，infoHtml 也是 null，
-- 连 getBookInfo 都返回空，于是首页「最近阅读」长期显示「暂无简介」。
-- 这类书的目录里通常自带一章「内容简介 / 作品简介」，正文就是书籍简介。
--
-- 做法（只在简介为空时触发，一次会话每本只试一次）：
--   1. 子进程里先调 getBookInfo（GET，快）；
--   2. 仍为空且有「内容简介」类章节 → 调 getBookContent 取该章正文；
--   3. 子进程把文本写进临时文件，主线程轮询取回（绝不冻 UI）；
--   4. 清洗成纯文本后写回 book.intro 和本地书架缓存，再回调调用方刷新那张卡。
--
-- 子进程只碰 socket/文件；失败静默（简介缺失不是错误，不能弹窗打扰阅读）。
local Safe = require("xread.core.err").scope("bookintro")
local Subproc = require("xread.core.subproc")
local MiuiUtil = require("xread.uikit.util")
local logger = require("logger")
local M = {}
-- 首页卡片简介区大约 5 行；400 字足够，再多也截断。
M.MAX_CHARS = 400
-- 「标题像简介」的章节名，按优先级匹配。
local TITLE_HINTS = {
    "内容简介", "作品简介", "书籍简介", "内容导读", "书本简介", "简介",
}
-- 各书源简介字段名不统一，按优先级取第一个非空字符串。
local INTRO_KEYS = {
    "intro", "description", "desc", "summary",
    "bookIntro", "introduction", "brief", "introText",
}
local TRIED = {}   -- bookUrl → true（仅本会话，防止每次重绘都再抓一遍）
local function safe(fn, ...)
    local ok, res = Safe.safe(fn, ...)
    if ok then return res end
    return nil
end
--- 清洗一段简介文本：去标签、压空白、截断。空串表示「没有」。
function M.clean(raw)
    local text = tostring(raw or "")
    if text == "" then return "" end
    local cleaned = safe(MiuiUtil.intro_text, text)
    if type(cleaned) ~= "string" or cleaned == "" then
        -- intro_text 需要带点上下文时才生效；退化成粗暴去标签 + 压空白
        cleaned = text:gsub("<[^>]->", " "):gsub("&nbsp;", " ")
            :gsub("&[a-z]+;", " "):gsub("%s+", " ")
    end
    cleaned = tostring(cleaned or "")
    -- 全角空格先换成半角（intro_text 常保留原文缩进的 U+3000），
    -- 再把换行/连续空白压成一个空格，最后去首尾空白。
    cleaned = cleaned:gsub("　", " "):gsub("%s+", " ")
        :gsub("^%s+", ""):gsub("%s+$", "")
    if MiuiUtil.utf8_len(cleaned) > M.MAX_CHARS then
        -- 按字符数截断并保证 UTF-8 边界，避免长中文简介按字节截断切在半个字符上。
        cleaned = MiuiUtil.utf8_truncate(cleaned, M.MAX_CHARS, ""):gsub("%s+$", "") .. "…"
    end
    return cleaned
end
--- 从 book 的各个别名字段里取出可用的简介（已清洗）。空串表示没有。
function M.text(book)
    if type(book) ~= "table" then return "" end
    for _, key in ipairs(INTRO_KEYS) do
        local v = book[key]
        if type(v) == "string" and v ~= "" then
            local cleaned = M.clean(v)
            if cleaned ~= "" then return cleaned end
        end
    end
    return ""
end
--- 在目录里找「内容简介」那一章。
function M.pickChapter(chapters)
    if type(chapters) ~= "table" then return nil end
    for _, hint in ipairs(TITLE_HINTS) do
        for _, c in ipairs(chapters) do
            local t = type(c) == "table" and tostring(c.title or c.name or "") or ""
            -- 「作者简介」是作者介绍，不是书籍简介，命中也要跳过
            if t ~= "" and not t:find("作者", 1, true)
                and t:find(hint, 1, true) then
                return c
            end
        end
    end
    return nil
end
-- 子进程：只碰网络与文件
local function childFetch(client, book, chapter, path)
    local text = ""
    Safe.safe(function()
        local info = client:getBookInfo(book, { timeout = 10 })
        if type(info) == "table" then
            text = M.text(info)
        end
    end)
    if text == "" and chapter then
        Safe.safe(function()
            text = M.clean(client:getBookContent(chapter, book) or "")
        end)
    end
    Subproc.write(path, text)
end
--- 确保这本书有简介；没有就后台补一次。
-- @param x 插件实例（需要 client / meta_cache）
-- @param book 书架书对象
-- @param on_done function(text) 补到简介时回调（主线程）
-- @return boolean 是否真的发起了后台补全
function M.ensure(x, book, on_done, scope)
    if type(book) ~= "table" or type(x) ~= "table" then return false end
    if M.text(book) ~= "" then return false end
    local key = tostring(book.bookUrl or book.name or "")
    if key == "" or TRIED[key] then return false end
    local client = x.client
    if not (client and client.accessToken) then return false end
    if not Subproc.available() then return false end
    local chapters = safe(function() return x.meta_cache:getChapters(book) end)
    local chapter = M.pickChapter(chapters)
    local LC = package.loaded["xread.core.lifecycle"]
        or (package.loaded["xread.core.shared"] and package.loaded["xread.core.shared"].services
            and package.loaded["xread.core.shared"].services.lifecycle)
    if not scope and LC and type(LC.app) == "function" then scope = LC.app() end
    TRIED[key] = true
    local path = Subproc.tmpPath("intro")
    local pid = Subproc.start{
        path = path, log_tag = "book_intro",
        child = function() childFetch(client, book, chapter, path) end,
    }
    if not pid then
        TRIED[key] = nil
        return false
    end
    local settled, cleanup_entry = false, nil
    local function detach_cleanup()
        if cleanup_entry and LC and type(LC.remove_cleanup) == "function" then LC.remove_cleanup(cleanup_entry) end
        cleanup_entry = nil
    end
    if scope and LC and type(LC.add_cleanup) == "function" then
        cleanup_entry = LC.add_cleanup(scope, function()
            cleanup_entry = nil
            if not settled then TRIED[key] = nil end
        end)
    end
    Subproc.watch(pid, {
        scope = scope,
        path = path, interval = .35, timeout = 20,
        on_result = function(raw)
            if settled then return end
            settled = true
            detach_cleanup()
            local cleaned = M.clean(raw)
            if cleaned == "" then return end
            book.intro = cleaned
            safe(function() x.meta_cache:updateShelfIntro(key, cleaned) end)
            logger.info("xread book_intro filled", tostring(book.name))
            if type(on_done) == "function" then safe(on_done, cleaned) end
        end,
        on_fail = function()
            if settled then return end
            settled = true
            detach_cleanup()
            TRIED[key] = nil
        end,
    })
    return true
end
return M
