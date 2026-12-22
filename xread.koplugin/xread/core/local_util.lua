local Err = require("xread.core.err")
local UIManager = require("ui/uimanager")
local Device = require("device")
local Event = require("ui/event")
local Autotest = require("xread.core.autotest")
local XUtil = require("xread.core.util")
local chapterCacheModule, comicLayoutModule, repaintModule
local function chapterCache() return chapterCacheModule or { purgeDir = function() end } end
local function comicLayout() return comicLayoutModule or { at = function() return nil end } end
local logger = require("logger")
local ffiutil = require("ffi/util")
local util = require("util")
local lfs = require("libs/libkoreader-lfs")
local _ = require("gettext")
local Timer = require("xread.core.timer")
local function repaint()
    return repaintModule or { setDirty = function() end }
end
local Paths = require("xread.core.paths")
local M = {}
local SHARED, BOOK_DIR
local zhText
local function reapSubProcess(pid, kill_first)
    if not pid then return end
    if kill_first then Err.safe("misc", "main.subproc.kill", nil, ffiutil.terminateSubProcess, pid) end
    for _ = 1, 40 do
        if ffiutil.isSubProcessDone(pid) then return end
        ffiutil.sleep(0.05)
    end
    Err.safe("misc", "main.subproc.kill2", nil, ffiutil.terminateSubProcess, pid)
    ffiutil.isSubProcessDone(pid)
end
local function reapSubProcessAsync(pid, tries)
    if not (pid and ffiutil and ffiutil.isSubProcessDone) then return end
    tries = (tries or 0) + 1
    local ok, done = Err.safe("misc", "main.subproc.done", nil, ffiutil.isSubProcessDone, pid)
    if ok and done then return end
    if tries > 20 then
        Err.safe("misc", "main.subproc.kill3", nil, ffiutil.terminateSubProcess, pid)
        return
    end
    Timer.fire("reap", 0.5, function() reapSubProcessAsync(pid, tries) end)
end
local function display_address(addr)
    -- core 层保持纯归一化，不反向 require net/backend。
    local s = tostring(addr or ""):gsub("^%s+", ""):gsub("%s+$", "")
    s = s:gsub("#.*$", "")
    s = s:gsub("^%a[%w+.-]*://", ""):gsub("/+$", "")
    return s ~= "" and s or _("未设置")
end
local function readPluginVersion()
    local src = debug.getinfo(1, "S").source or ""
    if src:sub(1, 1) == "@" then src = src:sub(2) end
    local root = src:match("^(.*)[/\\]xread[/\\]core[/\\]") or ""
    if root ~= "" then root = root .. "/" end
    local ok, meta = Err.safe("misc", "main.meta.load", nil, dofile, root .. "_meta.lua")
    if ok and type(meta) == "table" and meta.version then
        return tostring(meta.version)
    end
    return "0.0.0"
end
local function normTitle(s)
    return (tostring(s or ""):gsub("%s+", ""))
end
local function xreadTocEntries(ui)
    local tm = ui and ui.toc
    local raw = tm and tm.toc
    if type(raw) ~= "table" or #raw == 0 then return nil, nil end
    local list = {}
    for i = 1, #raw do
        local e = raw[i]
        local t = e and e.title
        if type(t) == "string" and t:gsub("%s", "") ~= "" then
            list[#list + 1] = e
        end
    end
    return list, raw
end
local function tocTitleAtPage(ui, pageno)
    if not (ui and ui.toc) then return nil end
    local p = tonumber(pageno) or 1
    local ok, t = Err.safe("misc", "main.toc.title", nil, function() return ui.toc:getTocTitleByPage(p) end)
    if ok and type(t) == "string" and normTitle(t) ~= "" then return normTitle(t) end
    local list = xreadTocEntries(ui)
    if not list then return nil end
    local best
    for i = 1, #list do
        if (tonumber(list[i].page) or 0) <= p then best = list[i] end
    end
    if best and type(best.title) == "string" then
        local bt = normTitle(best.title)
        if bt ~= "" then return bt end
    end
    return nil
end
local function titleEq(raw, want)
    if raw == nil or want == nil then return false end
    if normTitle(raw) == want then return true end
    local ok, conv = Err.safe("misc", "main.zh.convert", nil, zhText, tostring(raw))
    return ok and normTitle(conv) == want or false
end
local function chapterByTocTitle(ui, pageno, chapters, first, count, guess)
    local want = tocTitleAtPage(ui, pageno)
    if not want or type(chapters) ~= "table" then return nil end
    local last = math.min(#chapters, first + count - 1)
    local best, best_d
    for i = math.max(1, first), last do
        local ch = chapters[i]
        local raw = type(ch) == "table" and (ch.title or ch.name) or nil
        if titleEq(raw, want) then
            local d = guess and math.abs(i - guess) or 0
            if not best or d < best_d then best, best_d = i, d end
        end
    end
    return best
end
local function docFirstFromToc(ui, chapters)
    local toc = xreadTocEntries(ui)
    if not toc or #toc == 0 then return nil end
    if type(chapters) ~= "table" or #chapters == 0 then return nil end
    local want = normTitle(toc[1] and toc[1].title)
    if want == "" then return nil end
    local hits = {}
    for i = 1, #chapters do
        local ch = chapters[i]
        local raw = type(ch) == "table" and (ch.title or ch.name) or nil
        if raw and titleEq(raw, want) then hits[#hits + 1] = i end
    end
    if #hits == 1 then return hits[1] end
    if #hits == 0 then return nil end
    local near = tonumber(SHARED.index) or tonumber(SHARED.doc_first) or hits[1]
    local best, bd
    for _, i in ipairs(hits) do
        local d = math.abs(i - near)
        if not best or d < bd then best, bd = i, d end
    end
    return best
end
local function pageChapterIndex(ui, pageno, chapters, doc_first, doc_last)
    local cl = SHARED.comic_layout
    if type(cl) == "table" and #cl > 0 then
        local hit = comicLayout().at(cl, pageno)
        if hit and hit.chapter then
            local total_c = type(chapters) == "table" and #chapters or 0
            if total_c > 0 then
                return math.max(1, math.min(total_c, hit.chapter))
            end
            return hit.chapter
        end
    end
    local toc = xreadTocEntries(ui)
    local has_toc = type(toc) == "table" and #toc > 0
    local total = type(chapters) == "table" and #chapters or 0
    local first = tonumber(doc_first) or 1
    local doc_count = (tonumber(doc_last) or 0) - first + 1
    local doc_file = ui and ui.document and ui.document.file
    if doc_file and SHARED.doc_path and doc_file ~= SHARED.doc_path then
        first, doc_count = 1, 0
    end
    if doc_count > 0 and has_toc and #toc > doc_count + 1 then
        first, doc_count = 1, 0
    end
    if doc_count <= 0 and has_toc and total > 0 then
        local f = docFirstFromToc(ui, chapters)
        if f then
            first, doc_count = f, #toc
        end
    end
    pageno = tonumber(pageno) or 1
    local toc_idx = 0
    if has_toc then
        local lo, hi = 1, #toc
        while lo <= hi do
            local mid = math.floor((lo + hi) / 2)
            if (tonumber(toc[mid].page) or 0) <= pageno then
                toc_idx = mid
                lo = mid + 1
            else
                hi = mid - 1
            end
        end
        if toc_idx == 0 then toc_idx = 1 end
    end
    local idx
    if doc_count > 0 then
        local span = doc_count
        local use_toc = has_toc and #toc >= doc_count
        if use_toc and toc_idx > span then toc_idx = span end
        local guess
        if use_toc then
            guess = first + toc_idx - 1
        else
            local pages = 1
            local ok_pages, page_val = Err.safe("misc", "main.page.pages", nil, function()
                local footer = ui and ui.view and ui.view.footer
                return tonumber(footer and footer.pages) or 1
            end)
            if ok_pages then pages = tonumber(page_val) or 1 end
            local pos = math.max(0, math.min(1, (pageno - 1) / math.max(1, pages)))
            guess = first + math.floor(pos * span)
        end
        local by_title = use_toc and chapterByTocTitle(ui, pageno, chapters, first, span, guess) or nil
        idx = by_title or guess
    elseif has_toc then
        idx = toc_idx
        if total > 0 and #toc ~= total then
            idx = math.max(1, math.min(total, math.floor(idx / #toc * total + .5)))
        end
    else
        return nil
    end
    if total > 0 then idx = math.max(1, math.min(total, idx)) end
    return idx
end
local function chapterTitleAgrees(ui, pageno, chapters, idx)
    local want = tocTitleAtPage(ui, pageno)
    if not want then return nil end
    local ch = type(chapters) == "table" and chapters[tonumber(idx) or 0] or nil
    local raw = type(ch) == "table" and (ch.title or ch.name) or nil
    if raw == nil or tostring(raw) == "" then return nil end
    return titleEq(raw, want)
end
local ZhConvert
zhText = function(s)
    local mode = SHARED.zh_mode
    if mode == "s" or mode == "t" then
        if not ZhConvert then
            local ok_req, mod = Err.safe("misc", "main.zh.load", nil, require, "xread.core.zh_convert")
            ZhConvert = ok_req and mod or nil
        end
        if ZhConvert then
            local ok, out = Err.safe("misc", "main.zh.convert2", nil, ZhConvert.convert, tostring(s or ""), mode)
            if ok and out then return out end
        end
    end
    return s
end
local function htmlEscape(s)
    s = tostring(s or "")
    s = s:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")
    return s
end
local function chapterHtmlHead(title)
    return '<!DOCTYPE html><html><head><meta charset="utf-8"><title>'
        .. htmlEscape(title)
        .. '</title><style>'
        .. 'body { margin: 0; }'
        .. 'h1 { font-weight: bold; font-size: 1.8em; text-align: center; margin: 0.3em 0 0.8em 0; }'
        .. 'h2 { page-break-before: always; font-weight: bold; font-size: 1.2em; margin-top: 0.2em; margin-bottom: 0.6em; }'
        .. 'p { text-indent: 2em; margin: 0; }'
        .. '</style></head><body>'
end
-- 清理段首/段尾的 ASCII 与 Unicode 空白（含中文全角空格 U+3000、NBSP 等）。
-- 段落缩进统一由 CSS text-indent 控制，源文本自带缩进必须先剔除，否则会叠成 4em/6em。
local function trimUnicodeSpaces(s)
    s = tostring(s or "")
    local prev
    repeat
        prev = s
        s = s:gsub("^[ \t\r\n\f\v]+", ""):gsub("[ \t\r\n\f\v]+$", "")
        s = s:gsub("^\227\128\128", ""):gsub("\227\128\128$", "")
        s = s:gsub("^\194\160", ""):gsub("\194\160$", "")
        s = s:gsub("^\226\128[\128-\138]", ""):gsub("\226\128[\128-\138]$", "")
        s = s:gsub("^\226\128\175", ""):gsub("\226\128\175$", "")
        s = s:gsub("^\226\129\159", ""):gsub("\226\129\159$", "")
        s = s:gsub("^\239\187\191", ""):gsub("\239\187\191$", "")
    until s == prev
    return s
end
local function textToHtmlParas(text)
    local body = tostring(text or "")
    if SHARED.zh_mode == "s" or SHARED.zh_mode == "t" then body = zhText(body) end
    local out = {}
    for line in body:gmatch("[^\n]+") do
        line = trimUnicodeSpaces(line)
        if line ~= "" then out[#out + 1] = "<p>" .. htmlEscape(line) .. "</p>" end
    end
    return table.concat(out, "\n")
end
local function chapterBlock(title, text)
    return '<h2>' .. htmlEscape(zhText(tostring(title or ""))) .. '</h2>\n'
        .. textToHtmlParas(text) .. '\n'
end
local function bookCacheStem(book)
    local url = tostring(book.bookUrl or book.origin or book.name or "")
    return XUtil.hash64(url)
end
local function cleanupOldBatches(book, keep_index)
    local stem = bookCacheStem(book)
    local lo = math.max(1, (tonumber(keep_index) or 1) - 1)
    local hi = (tonumber(keep_index) or 1) + 1
    local removed, freed = 0, 0
    local ok, iter, dir_obj = Err.safe("misc", "main.dir.scan", nil, lfs.dir, BOOK_DIR)
    if not ok or not iter then return 0, 0 end
    for name in iter, dir_obj do
        local idx = tonumber(tostring(name):match("^" .. stem .. "_(%d+)%.html$"))
        if idx and (idx < lo or idx > hi) then
            local p = BOOK_DIR .. "/" .. name
            local sz = tonumber(lfs.attributes(p, "size")) or 0
            Err.safe("misc", "main.file.remove", nil, os.remove, p)
            chapterCache().purgeDir(p .. ".sdr")
            freed = freed + sz
            removed = removed + 1
        end
    end
    return removed, freed
end
local function removeBookCacheFiles(book)
    local prefix = bookCacheStem(book) .. "_"
    local ok, iter, obj = Err.safe("misc", "main.dir.scan3", nil, lfs.dir, BOOK_DIR)
    if not ok then return 0 end
    local targets = {}
    for name in iter, obj do
        if name:match("%.html$") or name:match("%.cbz$") or name:match("%.comic$")
            or name:match("%.part$") or name:match("%.part%.txt$") or name:match("%.done$")
            or name:match("%.man$") then
            if name:sub(1, #prefix) == prefix then
                targets[#targets + 1] = BOOK_DIR .. "/" .. name
            end
        end
    end
    for _, f in ipairs(targets) do Err.safe("misc", "main.file.remove2", nil, os.remove, f) end
    return #targets
end
local function comicMarkPath(book)
    return BOOK_DIR .. "/" .. bookCacheStem(book) .. "_.comic"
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
local function writeComicMark(book, hint)
    Err.safe("misc", "main.comic.mark.write", nil, function()
        util.makePath(BOOK_DIR)
        local path = comicMarkPath(book)
        local hash = tostring(XUtil.hash(tostring(book.bookUrl or book.name or "")))
        local old_f = io.open(path, "r")
        if old_f then
            local old = old_f:read("*a") or ""
            old_f:close()
            if old:match("book=([%w]+)") == hash then return end
        end
        local f = io.open(path, "w")
        if f then
            f:write(string.format("book=%s\nsrc=%s\nt=%d\n",
                hash, tostring(hint or "unknown"), os.time()))
            f:close()
        end
    end)
end
local function readWhole(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end
local function isComicBook(book)
    if type(book) ~= "table" then return false end
    if SHARED.is_comic and SHARED.book then
        local a = tostring(SHARED.book.bookUrl or SHARED.book.name)
        local b = tostring(book.bookUrl or book.name)
        if a == b then return true end
    end
    local path = comicMarkPath(book)
    if lfs.attributes(path, "mode") ~= "file" then return false end
    local content = readWhole(path) or ""
    local mark = content:match("book=([%w]+)")
    if mark and mark ~= tostring(XUtil.hash(tostring(book.bookUrl or book.name or ""))) then
        return false        -- 旧书/同名书留下的标记，不算
    end
    return true
end
local function isComic(book)
    local ok, v = Err.safe("misc", "main.comic.detect", nil,
        function() return isComicBook(book) end)
    return (ok and v) and true or false
end
local function isLocalBook(book, local_reading)
    if local_reading then return true end
    if type(book) ~= "table" then return false end
    if book.isLocal == true or book.local_file == true or book.localFile == true then return true end
    local url = tostring(book.bookUrl or book.url or ""):lower()
    if url:match("^local[-_]") or url:match("^file:") or url:match("^/") then return true end
    local origin = tostring(book.origin or ""):lower()
    if origin:match("^local") or origin:match("^file") then return true end
    local origin_name = tostring(book.originName or "")
    if origin_name:find("本地", 1, true) then return true end
    return false
end
local function fileSize(path)
    if not path then return 0 end
    local ok, size = Err.safe("misc", "main.file.size", nil, function() return lfs.attributes(path, "size") end)
    if ok and tonumber(size) then return tonumber(size) end
    return 0
end
local function disableEndPopup()
    if not G_reader_settings then return end
    if SHARED.prev_end_action == nil then
        SHARED.prev_end_action = G_reader_settings:readSetting("end_document_action") or "pop-up"
        if SHARED.prev_end_action ~= "nothing" then
            G_reader_settings:saveSetting("end_document_action", "nothing")
            G_reader_settings:flush()
            if SHARED.settings then
                SHARED.settings:saveSetting("_prev_end_action", SHARED.prev_end_action)
                SHARED.settings:flush()
            end
        end
    end
end
local function restoreEndPopup()
    if G_reader_settings and SHARED.prev_end_action then
        G_reader_settings:saveSetting("end_document_action", SHARED.prev_end_action)
        G_reader_settings:flush()
    end
    SHARED.prev_end_action = nil
    if SHARED.settings then
        SHARED.settings:delSetting("_prev_end_action")
        SHARED.settings:flush()
    end
end
local function drop_pending_repaint()
    Err.safe("misc", "main.repaint.drop_pending", nil, function()
        UIManager._dirty = {}
        UIManager._refresh_func_stack = {}
    end)
end
local function hotReload(ui, path, on_ok)
    if not ui or not ui.document or ui.document.file ~= path then return false end
    SHARED.reloading = true
    local resume_page = 1
    local ok_page, page_val = Err.safe("misc", "main.reload.page", nil, function()
        return tonumber(ui.document:getCurrentPage()) or 1
    end)
    if ok_page then resume_page = tonumber(page_val) or 1 end
    if Device.input and Device.input.inhibitInputUntil then
        Device.input:inhibitInputUntil(0.4)
    end
    local ok, err = Err.safe("misc", "main.reload", nil, function()
        ui:reloadDocument(function() drop_pending_repaint() end, true, function()
            if type(on_ok) == "function" then Err.safe("misc", "main.reload.on_ok", nil, on_ok) end
            UIManager:nextTick(function()
                if resume_page > 1 then
                    Err.safe("misc", "main.reload.goto_page", nil, ui.handleEvent, ui, Event:new("GotoPage", resume_page))
                end
                Err.safe("misc", "main.reload.footer", nil, function()
                    local footer = ui.view and ui.view.footer
                    if footer and footer.updateFooterText then
                        footer:updateFooterText(true)
                        repaint().setDirty(footer, "ui")
                    end
                end)
                if Autotest.enabled() then
                    Autotest.logf("hot_reload_resume page=%s", tostring(resume_page))
                end
            end)
        end)
    end)
    SHARED.reloading = false
    if not ok then
        logger.warn("xread hot reload failed:", tostring(err))
        Timer.after("local_util.reload_recover", 0.2, function()
            if UIManager._exit_code == nil then repaint().setDirty("all", "full") end
        end)
    end
    return ok == true
end
local function highres_time()
    local ok, socket = Err.safe("misc", "main.time.socket", nil, require, "socket")
    if ok and socket and socket.gettime then
        return socket.gettime(), true
    end
    return os.time(), false
end
local function autotest_now()
    local t, precise = highres_time()
    return precise and string.format("%.3f", t) or tostring(t)
end
local function now_ms()
    return highres_time() * 1000
end
local function readable_error(msg)
    local s = tostring(msg or "")
    s = s:gsub("[%w_%-%./]+%.lua:%d+:%s*", "")
    s = s:gsub("https?://%S+", _("（服务器地址）"))
    s = s:gsub("/[%w%.%-%_]+(:/?[%w%.%-%_]+)+/?", _("（本机文件）"))
    s = s:gsub("%s+", " ")
    local low = s:lower()
    if low:find("endpoint is not connected", 1, true)
            or low:find("connection refused", 1, true)
            or low:find("connect failed", 1, true) then
        return _("无法连接服务器（地址或端口不通）")
    elseif low:find("timed out", 1, true) or low:find("timeout", 1, true) then
        return _("连接超时（服务器无响应）")
    elseif low:find("name or service not known", 1, true)
            or low:find("host not found", 1, true) then
        return _("服务器地址无法解析")
    elseif low:find("network is unreachable", 1, true) then
        return _("网络不可达（检查 Wi-Fi）")
    end
    if #s > 90 then s = s:sub(1, 90) .. "…" end
    return s
end
local function readable_error_parts(msg)
    local s = readable_error(msg)
    local ob = s:find("（", 1, true)
    if ob and s:match("）$") then
        local cb = s:find("）", ob, true)
        if cb and cb > ob then
            return s:sub(1, ob - 1), s:sub(ob, cb + 2)
        end
    end
    return s, nil
end
local function moveItemAfter(tab_item_table, key, after_key)
    if type(tab_item_table) ~= "table" then return false end
    for _i, tab in ipairs(tab_item_table) do
        if type(tab) == "table" then
            local key_pos, after_pos
            for j, item in ipairs(tab) do
                if type(item) == "table" then
                    if item.id == key then key_pos = j end
                    if item.id == after_key then after_pos = j end
                end
            end
            if key_pos then
                if after_pos and key_pos ~= after_pos + 1 then
                    local item = table.remove(tab, key_pos)
                    if key_pos < after_pos then after_pos = after_pos - 1 end
                    table.insert(tab, after_pos + 1, item)
                elseif not after_pos and key_pos ~= 1 then
                    local item = table.remove(tab, key_pos)
                    table.insert(tab, 1, item)
                end
                return true
            end
        end
    end
    return false
end
function M.init(env)
    SHARED = env.SHARED
    BOOK_DIR = Paths.bookDir()
    -- core/local_util 通过组合根注入上层能力，保持 core 不反向 require cache/reader/uikit。
    chapterCacheModule = env.chapterCache
    comicLayoutModule = env.comicLayout
    repaintModule = env.repaint
end
local function docSpanFromToc(ui, chapters)
    local toc = xreadTocEntries(ui)
    if type(toc) ~= "table" or #toc == 0 or type(chapters) ~= "table" or #chapters == 0 then return nil end
    local first = docFirstFromToc(ui, chapters)
    if not first then return nil end
    local last = math.min(#chapters, first + #toc - 1)
    local want = normTitle(toc[#toc] and toc[#toc].title)
    if want ~= "" then
        for j = first, math.min(#chapters, first + #toc + 3) do
            local ch = chapters[j]
            if ch and titleEq(ch.title or ch.name, want) then last = j break end
        end
    end
    if last < first then last = first end
    return first, last
end
M.reapSubProcess = reapSubProcess
M.docSpanFromToc = docSpanFromToc
M.reapSubProcessAsync = reapSubProcessAsync
M.display_address = display_address
M.readPluginVersion = readPluginVersion
M.pageChapterIndex = pageChapterIndex
M.chapterTitleAgrees = chapterTitleAgrees
M.xreadTocEntries = xreadTocEntries
M.looksLikeComic = looksLikeComic
M.chapterHtmlHead = chapterHtmlHead
M.chapterBlock = chapterBlock
M.bookCacheStem = bookCacheStem
M.cleanupOldBatches = cleanupOldBatches
M.removeBookCacheFiles = removeBookCacheFiles
M.comicMarkPath = comicMarkPath
M.writeComicMark = writeComicMark
M.isComicBook = isComicBook
M.isComic = isComic
M.isLocalBook = isLocalBook
M.fileSize = fileSize
M.disableEndPopup = disableEndPopup
M.restoreEndPopup = restoreEndPopup
M.hotReload = hotReload
M.autotest_now = autotest_now
M.now_ms = now_ms
M.readable_error = readable_error
M.readable_error_parts = readable_error_parts
M.moveItemAfter = moveItemAfter
M.zhText = zhText
return M
