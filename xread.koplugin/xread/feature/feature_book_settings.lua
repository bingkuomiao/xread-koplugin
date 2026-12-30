-- xread.koplugin/xread/book_settings.lua
-- 书内设置：正文排版偏好（缩进 / 粗细 / 简繁）、进度同步（进入 / 退出）、
-- 以及正文里呼出的「设置」面板（页面管理 / 字体管理 / 同步管理）。
--
-- 从 main.lua 拆出（Batch 2），方法仍挂在同一个 XRead 类上。
local Safe = require("xread.core.err").scope("featurebooksettings")
local Context = require("xread.core.context")
local Plog = require("xread.core.plog")
local Autotest = require("xread.core.autotest")
local UIManager = require("ui/uimanager")
local util = require("util")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local _ = require("gettext")
local Night = require("xread.reader.reader_night")
local function chapterUrl(c)
    local u = type(c) == "table" and c.url or nil
    if type(u) ~= "string" or u == "" then u = type(c) == "table" and c.chapterUrl or nil end
    return type(u) == "string" and u ~= "" and u or nil
end
local M = {}
function M.setup(env)
    local XRead = env.XRead
    local SHARED = env.SHARED
    local chapterHtmlHead = env.chapterHtmlHead
    local chapterBlock = env.chapterBlock
    local fileSize = env.fileSize
    local hotReload = env.hotReload
    local LocalUtil = env.LocalUtil
    local function fontBoldEnabled(p)
        return tostring(SHARED.services.settings_log.getSetting(p, "font_bold", "0") or "0") == "1"
    end
    local function zhMode(p)
        local v = tostring(SHARED.services.settings_log.getSetting(p, "zh_convert", "none") or "none")
        return (v == "s" or v == "t") and v or "none"
    end
    local function syncOnExitEnabled(p)
        return tostring(SHARED.services.settings_log.getSetting(p, "sync_on_exit", "0") or "0") == "1"
    end
    local api = {}
    -- 段落缩进固定由正文 HTML 头部的 p{text-indent:2em} 控制，源文本自带空白由
    -- chapterBlock/trimUnicodeSpaces 自动剔除；这里仅负责样式表与局部夜晚源色。
    function api.applyParaIndent(self)
        local ui = Context.current(self)
        if not (ui and ui.document) then return end
        Safe.safe(function()
            -- 保留用户原有的样式表与样式微调，与正文局部夜晚深色源色（全局夜晚时由屏幕反色负责）。
            local tweaks = ""
            -- styletweak 只在开箱样式微调（cre）时挂到 ReaderUI 上；没开时是 nil，
            -- 以前这里靠 pcall 吞掉，日志里只会看到一条无意义的 [ERR]。
            local st = ui.styletweak
            if st and type(st.getCssText) == "function" then
                tweaks = st:getCssText() or ""
            end
            local css = ui.typeset and ui.typeset.css
            if not css then css = ui.document.default_css end
            if not css then return end
            ui.document:setStyleSheet(css, tweaks .. Night.bookNightCss(self))
            ui:handleEvent(require("ui/event"):new("UpdatePos"))
        end)
    end
    -- 字体粗细：0 = 常规(400)，1.5 = 偏粗（没有对应字重时由引擎合成）。
    -- force=true 用于关闭时把字重还原成 0；文档就绪时只在开启状态下覆盖，
    -- 避免把用户在原生菜单里调过的字重改回去。
    function api.applyFontBold(self, force)
        local ui = Context.current(self)
        if not (ui and ui.document) then return end
        local on = fontBoldEnabled(self)
        if not on and not force then return end
        Safe.safe(function()
            if ui.document.setFontBaseWeight then
                ui.document:setFontBaseWeight(on and 1.5 or 0)
            end
            ui:handleEvent(require("ui/event"):new("UpdatePos"))
        end)
    end
    -- ---------- 进度同步：进入同步 / 退出同步 ----------
    -- 进入同步：打开书籍时主动从云端拉一次进度，而不是只用本地缓存的旧书架位置。
    -- 退出同步：关闭书籍时把当前章节上传到云端。
    -- 默认「进入开、退出关」：开书位置跟随云端，关书不额外发请求。
    function api.syncOnOpenEnabled(self)
        return tostring(SHARED.services.settings_log.getSetting(self, "sync_on_open", "1") or "1") ~= "0"
    end
    SHARED.services.book_settings = api
    -- ---------- 打开书籍时的引擎加载进度条 ----------
    -- KOReader 核心在加载/渲染超过 2 秒时画一条进度条，位置固定在屏幕左上角。
    -- 开书慢时（首次只有一章、要等后端与 crengine）它会长时间挂在首页上，
    -- 实现见 xread/uikit/engine_progress.lua（替换 ReaderRolling.showEngineProgress）。
    function api.openProgressMode(self)
        local v = tostring(SHARED.services.settings_log.getSetting(self, "open_progress", "hide") or "hide")
        if v ~= "center" then v = "hide" end
        return v
    end
    --- 退出同步的实际动作：把当前章推到云端，并同步写进本地书架缓存
    function api.uploadProgressOnExit(self)
        if not syncOnExitEnabled(self) then
            Plog.dlogd("sync_exit", "skip reason=disabled")
            return
        end
        local book, idx = SHARED.session:get("book"), tonumber(SHARED.session:get("index"))
        if not (book and idx) then return end
        if not SHARED.services.backend._backendUsable(self) then
            Plog.dlogw("sync_exit", "skip chapter=%d reason=backend_unusable", idx)
            return
        end
        Plog.dlog("sync_exit", "submit chapter=%d zero=%d book=%s",
            idx, idx - 1, tostring(book.name))
        local committed = SHARED.services.reader_close._commitReadProgress(
            self, { upload = true, reason = "exit_upload" })
        if Autotest.enabled() then
            Autotest.log("sync_exit chapter=" .. tostring(committed or idx) .. " async=1")
        end
    end
    -- 简繁切换：切完要把当前正文文件按新模式重拼一遍再热重载，
    -- 否则已经在看的这一章还是旧字形（下一章才会生效）。
    -- 等面板关掉后再重载正文，否则热重载会把还开着的面板顶掉（用户看到弹窗自动消失）。
    function api.rewriteZhConvertNow(self)
        local mode = zhMode(self)
        SHARED.runtime:set("zh_mode", mode)
        local ui = Context.current(self)
        local book, chapters, index = SHARED.session:get("book"), SHARED.session:get("chapters"), SHARED.session:get("index")
        if not (ui and ui.document and book and chapters and index) then return end
        local txt_path = SHARED.session:get("txt_path")
        if txt_path ~= ui.document.file then return end   -- 不是从阅读X打开的书
        if tostring(txt_path or ""):sub(-4) == ".cbz" then
            SHARED.services.feedback.showInfo(self, _("漫画不支持简繁转换"))
            return
        end
        -- 先记录当前章内的相对页码；重写后新文档从 index 开始，不能沿用旧文档绝对页码。
        local resume_rel = 1
        Safe.safe(function()
            local cur_page = tonumber(ui.document:getCurrentPage()) or 1
            local start_page = LocalUtil.chapterStartPage(ui, chapters, index)
            if start_page then resume_rel = math.max(1, cur_page - start_page + 1) end
        end)
        local new_last
        local ok = Safe.safe(function()
            local max_chapters = tonumber(SHARED.services.settings_log.getSetting(self, "max_chapters", "3")) or 3
            local last = math.min(index + max_chapters - 1, #chapters)
            local parts = { chapterHtmlHead(book.name or "") }
            local n = 0
            for i = index, last do
                local ch = chapters[i]
                local text = self.chapter_cache:get(book, i, chapterUrl(ch))
                if not text then break end
                parts[#parts + 1] = chapterBlock(ch and ch.title or ("第" .. i .. "章"), text)
                n = n + 1
            end
            if n == 0 then error("no cached text") end
            -- 写临时文件再原子替换，失败/磁盘满不能截断当前正文文件。
            if not LocalUtil.writeAtomicFile(txt_path, table.concat(parts)) then error("write failed") end
            new_last = index + n - 1
        end)
        if not ok then
            logger.warn("xread zh convert rewrite failed")
            SHARED.services.feedback.showInfo(self, _("简繁切换失败，重新打开本章后生效"))
            return
        end
        -- 成功后再更新文档跨度：新文件从 index 开始，doc_first 必须同步归位。
        SHARED.session:set("doc_first", index)
        SHARED.session:set("doc_last", new_last)
        SHARED.session:set("txt_size", fileSize(txt_path))
        SHARED.services.lifecycle.next_tick(function()
            hotReload(ui, txt_path, nil, { resume_rel = resume_rel })
        end, SHARED.services.lifecycle.app())
    end
    -- ---------- 正文里的「设置」：页面管理 / 字体管理 / 同步管理（卡片分组） ----------
    require("xread.panels.book_settings_panel").setup(env)
end
return M
