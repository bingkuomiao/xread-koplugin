-- xread/quick/footer.lua —— 阅读器页脚恢复/应用/守护与目录注入。
local Autotest = require("xread.core.autotest")
local Context = require("xread.core.context")
local Err = require("xread.core.err")
local Event = require("ui/event")
local Footer = require("xread.reader.reader_footer")
local LocalUtil = require("xread.core.local_util")
local Night = require("xread.reader.reader_night")
local Plog = require("xread.core.plog")
local Screen = require("device").screen
local Timer = require("xread.core.timer")
local _ = require("gettext")
local Common = require("xread.quick.common")
local guard = Common.guard
local xlog = Common.xlog
local Turn = require("xread.quick.turn")
local M = {}
function M.setup(env)
    local XRead = env.XRead
    local SHARED = env.SHARED; local api = {}
    local function _beginChapterTurn(reason) return Turn.begin(SHARED, reason) end
    local function _endChapterTurn() return Turn.finish(SHARED) end
    local function shallowCopyTable(t)
        local o = {}
        if type(t) == "table" then
            for k, v in pairs(t) do o[k] = v end
        end
        return o
    end
    -- - 恢复被本插件改写的 footer 设置（关闭 xread 书时调用） 因为不再写 G_reader_settings，恢复只是把实例字段换回原表， 防止同一 ReaderUI
    -- 实例复用（reloadDocument 等）时残留定制样式。
    function api._restoreReaderFooter(self)
        local orig = self._footer_orig_settings
        if not orig then return end
        self._footer_orig_settings = nil
        local footer = Context.current(self) and Context.current(self).view and Context.current(self).view.footer
        if not footer then return end
        guard(function()
            footer.settings = orig
            footer.reclaim_height = orig.reclaim_height == true
            if footer.set_mode_index then footer:set_mode_index() end
            -- 与 _applyReaderFooter 对称：settings 变了就要重建 mode_list / 重算 has_no_mode，
            -- 否则恢复后 mode_list 仍是 xread 定制态，原生书的底栏显示/切换会错乱
            footer.mode_list = {}
            for i = 0, #footer.mode_index do
                footer.mode_list[footer.mode_index[i]] = i
            end
            if footer.set_has_no_mode then footer:set_has_no_mode() end
            if footer.updateFooterTextGenerator then footer:updateFooterTextGenerator() end
            -- 0.6.267（#7）：拆掉页尾章节名的简繁包装，别把改动留给原生书
            local toc = footer.ui and footer.ui.toc
            if toc and toc._xread_zh_title then
                toc.getTocTitleByPage = toc._xread_zh_title_orig
                toc._xread_zh_title, toc._xread_zh_title_orig = nil, nil
            end
            -- 还原原来的显示模式（xread 里可能被切成 off / page_progress）
            local orig_mode = self._footer_orig_mode
            self._footer_orig_mode = nil
            if footer.applyFooterMode and orig_mode ~= nil then
                footer:applyFooterMode(orig_mode)
            end
            if footer.updateFooterContainer then footer:updateFooterContainer() end
            -- 退出本书时把书内夜晚改过的页脚颜色还原成默认（白底黑字）， 否则同一 ReaderUI 实例的底栏会留着白字，下本书的白色页脚上看不见
            local Blitbuffer = require("ffi/blitbuffer")
            if footer.footer_content then
                footer.footer_content.background = Blitbuffer.COLOR_WHITE
            end
            if footer.footer_text then
                footer.footer_text.fgcolor = Blitbuffer.COLOR_BLACK
            end
            if footer.resetLayout then footer:resetLayout(true) end
            Footer.footerUpdate(self, true)   -- 0.6.129：统一出口
        end)
    end
    function api._applyReaderFooter(self)
        local footer = Context.current(self) and Context.current(self).view and Context.current(self).view.footer
        if not footer or not footer.settings then
            if Autotest.enabled() then
                Autotest.log("footer apply: no footer")
            end
            return
        end
        local ok, err = guard(function()
            --
            -- 内部还有好几条「绕过插件、直接调 updateFooterText / onUpdateFooter」的路径： · ReaderFooter:onReaderReady
            -- -> rescheduleFooterAutoRefreshIfNeeded 的定时器 -> onUpdateFooter(shouldBeRepainted())  ←
            -- 首开/换章时返回 true · refreshFooter() / 任何 UpdateFooterPage 事件 它们照样走 force_repaint 分支「只重绘页尾
            -- 次「页码先于正文」。
            --
            -- 包在实例方法上，谁调用都逃不掉门控：窗口内 force 一律降级为 false （文本照常重算，交给正文那一帧一起画）。KOReader 在 onReaderReady
            -- 里会把 updateFooterText 重新赋成 _updateFooterText，所以每次进这里都核对一次 当前函数是否已被我们包过，被覆盖就重新包。
            -- 0.6.267（问题归档 #7）：页尾章节名走和正文同一套简繁转换。
            -- KOReader 的 book_chapter 项直接取 ui.toc:getTocTitleByPage()，不经过 zhText，
            -- 于是开简繁后正文变了、漫画/小说的页尾章节名还是原文。这里在实例上包一层，
            -- 只在 xread 阅读期间生效，_restoreReaderFooter 里还原。
            local toc = footer.ui and footer.ui.toc
            if toc and type(toc.getTocTitleByPage) == "function"
                and toc.getTocTitleByPage ~= toc._xread_zh_title then
                local orig_title = toc.getTocTitleByPage
                local wrapped_title = function(toc_self, page)
                    local text = orig_title(toc_self, page)
                    local mode = SHARED.runtime:get("zh_mode")
                    local zh = LocalUtil.zhText
                    if text == nil or (mode ~= "s" and mode ~= "t")
                        or type(zh) ~= "function" then
                        return text
                    end
                    local ok, out = Err.safe("misc", "footer.zh.title", nil, zh, text)
                    if ok and out then return out end
                    return text
                end
                toc._xread_zh_title = wrapped_title
                toc._xread_zh_title_orig = orig_title
                toc.getTocTitleByPage = wrapped_title
            end
            if footer.updateFooterText ~= footer._xread_gated then
                local orig_update = footer.updateFooterText
                if type(orig_update) == "function" then
                    local function split_footer_text(text)
                        local i = tostring(text or ""):find("    ", 1, true)
                        if not i then return nil end
                        local s = tostring(text or "")
                        local prefix, tail = s:sub(1, i - 1), s:sub(i):gsub("^ +", "")
                        if prefix == "" or tail == "" then return nil end
                        return prefix, tail
                    end
                    local gated = function(self_footer, force, full)
                        -- 两个参数都要降级：force 走「只画页尾 + 局部刷」，full 走 「整屏 ui 刷 ReaderUI」，两者都是「页尾抢先落地」的形态。
                        -- 门控窗口内一律只重算文本，等正文那一帧一起画。
                        if SHARED.tasks:get("footer_gate") then
                            if force then force = false end
                            if full then full = false end
                            self_footer._xread_last_footer_region = nil
                            return orig_update(self_footer, force, full)
                        end
                        -- 0.7.89：章内翻页只改右侧页码时，先只更新文本/布局，再只刷右端页码小区域；
                        -- 章节名（前缀）变了、首次布局或页尾不可见时仍回退原生整条页尾刷新。
                        if force and not full and self_footer.view and self_footer.view.footer_visible
                                and not self_footer.visibility_change
                                and self_footer.footer_text and type(self_footer.genFooterText) == "function" then
                            -- 用本包装层上次真正刷过的文本作基线；footer.footer_text.text 可能
                            -- 已被原生 onPageUpdate(false) 提前更新，不能当旧文本比较。
                            local prev_text = tostring(self_footer._xread_wrapper_painted or "")
                            local ok_call = guard(function() orig_update(self_footer, false, false) end)
                            if ok_call then
                                local new_text = tostring(self_footer.footer_text.text or "")
                                local pp, pt = split_footer_text(prev_text)
                                local np, nt = split_footer_text(new_text)
                                local region
                                if pp and np and pp == np and pt ~= nt then
                                    region = Footer.footerPartialRegion(self_footer, pt, nt)
                                end
                                self_footer._xread_wrapper_painted = new_text
                                self_footer._xread_last_footer_region = region
                                if Footer.repaintFooter(self_footer, region) then
                                    if region then
                                        Plog.dlogd("footer_partial",
                                            "region=%sx%s+%s+%s page=%s",
                                            tostring(region.w), tostring(region.h),
                                            tostring(region.x), tostring(region.y),
                                            tostring(nt))
                                    end
                                    return
                                end
                                self_footer._xread_last_footer_region = nil
                            end
                        end
                        self_footer._xread_last_footer_region = nil
                        return orig_update(self_footer, force, full)
                    end
                    footer._xread_gated = gated
                    footer._xread_gated_orig = orig_update
                    footer.updateFooterText = gated
                end
            end
            -- 备份原始设置（只在第一次进入时），再在副本上改。 原实现直接把 footer.settings（即 G_reader_settings 里的表）改掉并
            -- saveSetting + flush() 落盘：读一本 xread 的书之后，再打开任何原生
            -- EPUB/TXT，底部栏也被改成「章节名+页码」、时间/电量/百分比全部消失， 且不会自动恢复（用户原配置已被覆盖）。
            if not self._footer_orig_settings then
                self._footer_orig_settings = shallowCopyTable(footer.settings)
                -- 记下原始显示模式：关掉「页尾页码」时会把 mode 切成 off， 离开本书时必须还原，否则再打开原生 EPUB 底栏就再也出不来
                self._footer_orig_mode = footer.mode
            end
            local s = shallowCopyTable(footer.settings)
            footer.settings = s
            -- 0.6.224：正文末行到页脚页码的空白偏大，根因是底栏容器高度可能被 用户/历史配置设得过高（页码贴在容器底部，容器上半截都是空的）。 这里统一把 xread
            -- 阅读态的底栏容器压到紧凑高度，并去掉额外底边距； 只改本次阅读的副本，不写回全局 KOReader 设置。
            local before_ch = tonumber(s.container_height)
            local compact_ch = math.min(20, tonumber(before_ch) or 20)
            -- 0.7.69：页脚离屏幕底边留出呼吸位（bottom_padding），正文底边距收小，
            -- 正文末行更贴近页码；容器高度仍保持紧凑。
            local FOOTER_BOTTOM_PAD = 8
            s.container_height = compact_ch
            s.container_bottom_padding = FOOTER_BOTTOM_PAD
            footer.bottom_padding = Screen:scaleBySize(FOOTER_BOTTOM_PAD)
            footer.height = Screen:scaleBySize(compact_ch)
            if footer.text_container and footer.text_container.dimen then
                footer.text_container.dimen.h = footer.height
            end
            xlog("info", "footer_geom",
                "container_height=%s->%s footer_height=%s frame_h=%s bottom_pad=%s",
                tostring(before_ch), tostring(compact_ch), tostring(footer.height),
                tostring(footer.footer_content and footer.footer_content:getSize().h),
                tostring(footer.bottom_padding))
            s.disable_progress_bar = true          -- 去掉进度条
            s.all_at_once = true                   -- 默认只显示一项，必须打开才能同显多项
            -- 关掉默认开启的其它元素，只保留：章节名 + 弹性填充 + 页码
            s.time, s.pages_left, s.percentage = false, false, false
            s.book_time_to_read, s.chapter_time_to_read = false, false
            s.battery = false
            -- 打开需要的三个元素；dynamic_filler 用空格撑满中间，实现左右两端对齐
            s.book_chapter = true
            s.dynamic_filler = true
            s.page_progress = true
            s.book_chapter_max_width_pct = 60      -- 长章节名最多占屏宽 60%，超出省略号截断
            s.order = { "book_chapter", "dynamic_filler", "page_progress" }
            footer:set_mode_index()
            -- set_mode_index 只重建 mode_index（模式名数组），不重建 mode_list（name→index 映射），
            -- 也不重算 has_no_mode、不更新 view.footer_visible。这三样正是决定底栏是否显示的关键，
            -- init() 里是依次做的；这里改 settings 后必须同样补齐，否则底栏「消失」、页码不显示。
            footer.mode_list = {}
            for i = 0, #footer.mode_index do
                footer.mode_list[footer.mode_index[i]] = i
            end
            if footer.set_has_no_mode then footer:set_has_no_mode() end
            footer:updateFooterTextGenerator()
            footer:updateFooterContainer()
            -- 强制把底栏置为可见（切到 page_progress 模式），并触发可见性变化通知， 让 ReaderView 重新为底栏分配显示空间； 「正文设置 → 页面管理 →
            -- 页尾页码」关掉时改切 off 模式（footer_visible=false， 正文会把这一行的高度收回去）。
            local footer_visible = SHARED.services.settings_log.getSetting(self, "reader_footer", "1") ~= "0"
            -- 0.7.69：隐藏页尾时让页脚不占正文空间（使用完整屏高），显示时仍由
            -- KOReader 按 footer:getHeight() 为正文预留页脚条高度。
            footer.settings.reclaim_height = not footer_visible
            footer.reclaim_height = not footer_visible
            if not footer_visible then
                if footer.mode_list and footer.mode_list.off ~= nil then
                    footer:applyFooterMode(footer.mode_list.off)
                elseif footer.applyFooterMode then
                    footer:applyFooterMode(0)
                end
            elseif footer.applyFooterMode and footer.mode_list.page_progress then
                footer:applyFooterMode(footer.mode_list.page_progress)
            end
            -- updateFooterContainer 重建了 positioner（dimen 为空），必须强制重算布局
            footer:resetLayout(true)
            xlog("info", "footer_geom_after",
                "frame_h=%s text_container_h=%s footer_h=%s view_visible_h=%s",
                tostring(footer.footer_content and footer.footer_content:getSize().h),
                tostring(footer.text_container and footer.text_container:getSize().h),
                tostring(footer:getHeight()),
                tostring(Context.current(self) and Context.current(self).view
                    and Context.current(self).view.visible_area
                    and Context.current(self).view.visible_area.h))
            -- 0.7.69：正文到页脚的间距与隐藏回收统一在这里计算。
            -- 显示页脚：正文底边距只留 2（加上页脚条高度后，末行贴近页码）；
            -- 隐藏页脚：reclaim_height=true 不再叠加 footer:getHeight()，正文底边距用 5，
            -- 原页脚区域还给正文。
            local ui = Context.current(self)
            local doc = ui and ui.document
            if doc and doc.configurable then
                local c = doc.configurable
                local b = tonumber(c.b_page_margin)
                local want_b = footer_visible and 2 or 5
                xlog("info", "footer_margin_geom",
                    "b_page_margin=%s top=%s h=%s/%s footer_h=%s",
                    tostring(b), tostring(c.t_page_margin),
                    tostring(c.h_page_margins and c.h_page_margins[1]),
                    tostring(c.h_page_margins and c.h_page_margins[2]),
                    tostring(footer:getHeight()))
                local margins = {
                    c.h_page_margins and c.h_page_margins[1] or 28,
                    c.t_page_margin or 28,
                    c.h_page_margins and c.h_page_margins[2] or 28,
                    want_b,
                }
                local mkey = tostring(doc.file or "") .. "|" .. tostring(doc) .. "|"
                    .. tostring(footer_visible and 1 or 0) .. "|" .. tostring(want_b)
                    .. "|" .. tostring(margins[1]) .. ":" .. tostring(margins[2]) .. ":" .. tostring(margins[3])
                if self._xread_margin_key ~= mkey then
                    self._xread_margin_key = mkey
                    local old_b = b
                    c.b_page_margin = want_b
                    local ok_margin, err_margin = guard(function()
                        ui:handleEvent(Event:new("SetPageMargins", margins))
                    end)
                    xlog("info", "footer_margin",
                        "b_page_margin=%s->%s visible=%s ok=%s err=%s",
                        tostring(old_b), tostring(want_b), tostring(footer_visible),
                        tostring(ok_margin), tostring(err_margin))
                end
            end
            -- updateFooterText）， 不再人为延迟，避免「页码先于正文」或「正文先出、页码后出」的时序错位。 注意：这里**不再**
            -- G_reader_settings:saveSetting("footer", s) + flush()。 那两行会把定制永久写进用户全局配置，影响之后打开的所有原生书。
        end)
        if Autotest.enabled() then
            Autotest.log("footer apply: " .. tostring(ok) .. " " .. tostring(err))
        end
        -- 底栏刚被按白底重建：书内夜晚时要把底色/文字色再翻一次
        Night.applyReaderChromeNight(self)
    end
    -- 自带「点页尾切换底栏模式」的分区（readerfooter_tap），点几次就把 footer 切到
    -- off（view.footer_visible=false），插件定制的「章节名+页码」也没了； 用户自己也不确定是不是误触。两道保险：main.lua 的
    -- xread_footer_guard 分区吞掉 页尾条上的点击；这里再挂一个低频看门狗，任何路径把底栏切走都按设置挂回来。
    local function _footerModeDrifted(self)
        local view = Context.current(self) and Context.current(self).view
        local footer = view and view.footer
        if not footer then return false end
        if view.footer_visible == false then return true end
        local off_idx = footer.mode_list and footer.mode_list.off
        if off_idx ~= nil and footer.mode == off_idx then return true end
        -- 底栏还在，但当前模式已经不是「章节名 + 页码」（原生切换会切到时间/百分比等）
        local want = footer.mode_list and footer.mode_list.page_progress
        if want ~= nil and footer.mode ~= want then return true end
        return false
    end
    function api.ensureReaderFooterVisible(self)
        if not (Context.current(self) and Context.current(self).document) then return false end
        -- 「页尾页码」在正文设置里被关掉时不再强行显示
        if SHARED.services.settings_log.getSetting(self, "reader_footer", "1") == "0" then return false end
        if not _footerModeDrifted(self) then return false end
        local before
        guard(function()
            before = tostring(Context.current(self).view.footer and Context.current(self).view.footer.mode)
        end)
        guard(function() api._applyReaderFooter(self) end)
        Plog.dlog("footer_guard", "restore footer mode_before=%s", tostring(before))
        return true
    end
    -- 0.7.109：去掉常驻 1.5s 轮询看门狗，改在 applyFooterMode 入口纠偏，零定时器开销。
    function api._startFooterGuard(self)
        local guard_off = os.getenv("XREAD_FOOTER_GUARD") == "0"
        if Autotest.enabled() then Autotest.log("footer_guard " .. (guard_off and "disabled" or "start")) end
        if guard_off then return end
        guard(function()
            local ui = Context.current(self)
            local footer = ui and ui.view and ui.view.footer
            if not footer or type(footer.applyFooterMode) ~= "function" then return end
            if footer.applyFooterMode == footer._xread_mode_guard then return end
            local orig = footer.applyFooterMode
            local function guarded(f, mode)
                -- 仅 xread 阅读期间生效；_restoreReaderFooter 清空 _footer_orig_settings 后放行还原
                local cur = Context.current(self)
                if self._footer_orig_settings and cur and cur.view and cur.view.footer == f then
                    local ml = f.mode_list or {}
                    local want = SHARED.services.settings_log.getSetting(self, "reader_footer", "1") ~= "0" and ml.page_progress or ml.off
                    if want ~= nil and mode ~= want then
                        Plog.dlog("footer_guard", "restore footer mode_before=%s", tostring(mode))
                        mode = want
                    end
                end
                return orig(f, mode)
            end
            footer._xread_mode_guard = guarded
            footer.applyFooterMode = guarded
        end)
    end
    -- 扫描 TXT 正文里的 "== 章节标题 ==" 行，构建 页码->章节 映射并注入 KOReader TOC。 HTML 正文：crengine 从 h2 自动生成原生
    -- TOC，无需注入；纯 TXT 才走扫描注入。 0.6.236：用屏上文档自己的 TOC 校正「这一份 html 到底含哪几章」。
    -- 不修的话本批末章续章会从「已经在本文件里的下一章」重开一份新 html（读过的又出现）， 页脚的 first/last 也会和屏上文档对不上（正文 534、页尾 533 这类）。
    function api._syncDocSpanFromToc(self)
        local ui = Context.current(self)
        local doc = ui and ui.document
        if not (doc and doc.file and SHARED.session:get("txt_path") == doc.file) or SHARED.session:get("is_comic") then return end
        if type(SHARED.session:get("chapters")) ~= "table" then return end
        local ok, f, l = guard(function() return LocalUtil.docSpanFromToc(ui, SHARED.session:get("chapters")) end)
        if not ok or not f or not l then return end
        if tonumber(SHARED.session:get("doc_first")) == f and tonumber(SHARED.session:get("doc_last")) == l then return end
SHARED.session:set("doc_first", f); SHARED.session:set("doc_last", l)
        Plog.dlog("doc_span", "first=%d last=%d file=%s", f, l,
            tostring(doc.file:match("[^/\\]+$")))
    end
    function api._injectTocFromText(self)
        local ui = Context.current(self)
        local doc = ui and ui.document
        if not (doc and ui.toc) then return end
        if not (doc.file and SHARED.session:get("txt_path") == doc.file) then return end
        -- （几百页 × 每帧 25 页的扫描会拖慢首屏和翻页），目录直接用 comic_layout。
        if SHARED.session:get("is_comic") then return end
        -- 原生 TOC 已有内容（HTML h2）：直接用，不注入
        local native = ui.toc.toc
        if type(native) == "table" and #native > 0 then
            -- crengine 会把 <title> 标签也生成一条「空标题」TOC 条目（通常在 page=1）。 footer 的 book_chapter 通过
            -- getTocTitleByPage 命中的是「本页第一条」， 空标题条目会让正文底部左侧章节名显示为空。这里过滤掉空标题条目（page 映射不变）。
            local cleaned = {}
            for _, e in ipairs(native) do
                local t = e and e.title
                if type(t) == "string" and t:gsub("%s", "") ~= "" then
                    cleaned[#cleaned + 1] = e
                end
            end
            if #cleaned > 0 then
                ui.toc.toc = cleaned
                api._syncDocSpanFromToc(self)
                Footer.footerUpdate(self, true)   -- 0.6.129：ReaderUI:init 阶段不再单独刷页尾
            end
            if Autotest.enabled() then
                Autotest.log("toc injected: native " .. tostring(#native)
                    .. " cleaned " .. tostring(#cleaned))
            end
            return
        end
        if os.getenv("XREAD_NO_TOC_SCAN") == "1" then return end
        local pages = 0
        guard(function() pages = doc:getPageCount() or 0 end)
        if pages < 1 then return end
        local items = {}
        local scan  -- 分批扫描，每帧 25 页，避免卡住翻页交互
        scan = function(from)
            if not (Context.current(self) and Context.current(self).document == doc) then return end  -- 已换书/退出
            local to = math.min(pages, from + 24)
            for p = from, to do
                local ok, found = guard(function()
                    local x0 = doc:getPageXPointer(p)
                    if not x0 then return nil end
                    local x1 = doc:getPageXPointer(p + 1)   -- 超界返回 nil 时退化为单点
                    local text
                    if x1 then
                        text = doc:getTextFromXPointers(x0, x1)
                    else
                        text = doc:getTextFromXPointer(x0)
                    end
                    if not text or text == "" then return nil end
                    local list = {}
                    for line in text:gmatch("[^\n]+") do
                        local t = line:match("^==%s*(.-)%s*==$")
                        if t and t ~= "" then list[#list + 1] = t end
                    end
                    return list
                end)
                if ok and type(found) == "table" then
                    for _, t in ipairs(found) do
                        items[#items + 1] = { page = p, title = t }
                    end
                end
            end
            if to < pages then
                Timer.after("quick.toc_scan", 0.05, function() scan(to + 1) end, Timer.book_scope())
            elseif #items > 0 then
                guard(function()
                    ui.toc.toc = items
                    api._syncDocSpanFromToc(self)
                    Footer.footerUpdate(self, true)   -- 0.6.129：统一出口
                    if Autotest.enabled() then
                        Autotest.log("toc injected: " .. tostring(#items))
                    end
                end)
            end
        end
        Timer.after("quick.toc_scan", 1.5, function() scan(1) end, Timer.book_scope())
    end
    SHARED.services.reader_footer = api
    -- open_path / ui.document 都已清空再调用，避免换章窗口误伤。
end
return M
