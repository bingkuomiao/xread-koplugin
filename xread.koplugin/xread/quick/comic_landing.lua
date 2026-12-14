-- xread/quick/comic_landing.lua —— 章内页码生成器与漫画落点校准（原 install_comic_landing）。

local ComicLayout = require("xread.reader.comic_layout")
local _ = require("gettext")
local Common = require("xread.quick.common")
local Trace = require("xread.core.trace")
local guard = Common.guard

local xlog = Common.xlog
local comicDocPages = Common.comicDocPages
local M = {}

function M.setup(env)
    local SHARED = env.SHARED
    local pageChapterIndex = env.pageChapterIndex

    local SHARED = env.SHARED
    local pageChapterIndex = env.pageChapterIndex

    -- 章内页码：覆盖 KOReader footer 的 page_progress 生成器。 只对「从阅读X打开的书」生效（doc.file == SHARED.txt_path）： 显示
    -- 当前章内第几页 / 本章总页数（如 3/10）；其他书保留 KOReader 原生行为。
    do
        local ok_rf, ReaderFooter = guard(require, "apps/reader/modules/readerfooter")
        if ok_rf and ReaderFooter and type(ReaderFooter.textGeneratorMap) == "table" then
            ReaderFooter.textGeneratorMap.page_progress = function(footer)
                local is_xread = SHARED.txt_path
                    and footer.ui and footer.ui.document
                    and footer.ui.document.file == SHARED.txt_path
                if is_xread then
                    -- 0.6.128：门控已移除，页码由 ReaderFooter 原生绘制。 0.6.173：以文档自身为准。换章那一瞬
                    -- footer.pageno/pages 可能还是 上一份文档的缓存值（真机就是「跳 174 后右下角 1 / 73」——73 是旧
                    -- 文档的页数，新文档其实只有 6 页/章）。
                    local doc = footer.ui and footer.ui.document
                    local pageno = (doc and doc.getCurrentPage and doc:getCurrentPage())
                        or footer.pageno or 1
                    local pages = (doc and doc.getPageCount and doc:getPageCount())
                        or footer.pages or 1
                    -- 0.6.176：页码诊断（调试级别，进 xread_debug.log）。 src 标明这次用的是哪条分支，配合 first/last/doc/dpath
                    -- 一眼看出 「记账是否属于屏上这份文档」——「1 / 66」「1 / 7」这类问题都从这里定位。
                    local toc
                    local function logpick(src, out)
                        local dname = "-"
                        guard(function()
                            dname = footer.ui.document.file:match("[^/\\]+$") or "-"
                        end)
                        -- 同一页可能连续生成 2~3 次，内容相同就只记一条，日志可读性优先
                        local key = tostring(pageno) .. "|" .. tostring(out) .. "|" .. tostring(src)
                        if Trace._diag_page_key ~= key then
                            Trace._diag_page_key = key
                            xlog("debug", "footer_page",
                                "src=%s out=%s pageno=%s pages=%s toc=%s first=%s last=%s doc=%s dpath=%s",
                                tostring(src), tostring(out), tostring(pageno), tostring(pages),
                                tostring(type(toc) == "table" and #toc or 0),
                                tostring(SHARED.doc_first), tostring(SHARED.doc_last), dname,
                                tostring(SHARED.doc_path and SHARED.doc_path:match("[^/\\]+$") or "-"))
                        end
                        return out
                    end
                    -- 0.6.138：漫画包没有 TOC，显示「本话内第几页 / 本话共几页」，
                    -- 而不是整包页码（一包 5 话时后者会显示成 137/300 这种，对不上任何一话）。
                    local cl = SHARED.comic_layout
                    if type(cl) == "table" and #cl > 0 then
                        local hit = ComicLayout.at(cl, pageno)
                        if hit then
                            -- 单话一包以包内真实页数为准：布局 in_pages 过期会让最后两页 都显示成同一个「9 / 9」（真机第22话就是这么出现的）。
                            local total_eff = hit.in_pages
                            local dpg = comicDocPages(env, hit.chapter, footer.ui)
                            if dpg then total_eff = dpg end
                            local page_eff = pageno
                            if total_eff and page_eff > total_eff then page_eff = total_eff end
                            return logpick("comic",
                                string.format("%d / %d", page_eff, total_eff))
                        end
                    end
                    local tm = footer.ui and footer.ui.toc
                    -- 0.6.175：toc 是懒加载的（resetToc 只置 nil，fillToc 用到才建）。
                    -- 换文档后不主动 fill，就会一直读到上一份文档留下的旧表。
                    if tm and not tm.toc and tm.fillToc then
                        guard(function() tm:fillToc() end)
                    end
                    toc = tm and tm.toc
                    -- 0.6.173：目录刚建好的一两秒里，所有条目 page 都还是 1（页码未算）， 二分命中会落到最后一条，next_start 取不到 →
                    -- 用「文档总页数」兜底， 真机表现为跳章后右下图示成「1 / 73」，翻一页才变回「1 / 6」。
                    -- 这里先把条目整理成「有效页码序列」：过滤空标题、要求页码单调递增； 不满足就退回同一份文档上一次算好的快照（TOC 中途被清空时也能顶住）。
                    local entries, valid = {}, false
                    local expect = (tonumber(SHARED.doc_last) or 0)
                        - (tonumber(SHARED.doc_first) or 0) + 1
                    if type(toc) == "table" and #toc > 0 then
                        for _, e in ipairs(toc) do
                            local t = e and e.title
                            local p = tonumber(e and e.page)
                            if type(t) == "string" and t:gsub("%s", "") ~= "" and p and p > 0 then
                                entries[#entries + 1] = p
                            end
                        end
                        valid = #entries > 0 and entries[1] == 1
                        for i = 2, #entries do
                            if entries[i] <= entries[i - 1] then valid = false break end
                        end
                        -- 0.6.175：用「首条标题 == doc_first 那一章的标题」判断目录是否过期。 0.6.176 删除该判断：运行时
                        -- chapters[N] 的标题与 N 并不严格对应 （chapters[151] 实测是「第150章」、chapters[401]
                        -- 是「第410章」）， 这条校验会把**有效**的目录判成过期，整段走回退 → 页码冻结。 目录是否可用只看它自身：条目标题非空、页码从 1
                        -- 起单调递增、 末条页码不超过文档总页数（换文档后旧表页码会越界，仍能拦住）。
                        if valid and entries[#entries] > pages then valid = false end
                    end
                    local doc_file = footer.ui and footer.ui.document and footer.ui.document.file
                    -- 0.6.176：章数记账（doc_first..doc_last）只在「文件对得上」时可信。 switchDocument
                    -- 失败时屏上还是上一份文档（真机：11 章 66 页， 记账却只有 1 章），按它估章页数会算出「1 / 7」这种恒定值。
                    local doc_span
                    if not (doc_file and SHARED.doc_path and doc_file ~= SHARED.doc_path) then
                        doc_span = (tonumber(SHARED.doc_last) or 0)
                            - (tonumber(SHARED.doc_first) or 0) + 1
                    end
                    local pages_src = "toc"
                    if valid then
                        SHARED._toc_page_snap = { file = doc_file, pages = entries, doc_pages = pages }
                    elseif doc_file then
                        local snap = SHARED._toc_page_snap
                        -- 快照只在「同一份文档、页数没因重排而大幅变化」时可用， 否则会把旧分页的页码带进新排版。
                        if snap and snap.file == doc_file and type(snap.pages) == "table"
                            and tonumber(snap.doc_pages) == pages
                            and (not expect or expect <= 0 or #snap.pages == expect) then
                            entries, valid = snap.pages, true
                            pages_src = "snapshot"
                        end
                    end
                    if valid then
                        local idx = 0
                        for i = 1, #entries do
                            if entries[i] <= pageno then idx = i else break end
                        end
                        if idx > 0 then
                            local start_page = entries[idx]
                            local next_start = entries[idx + 1]
                            local total
                            if next_start then
                                total = next_start - start_page
                            elseif #entries == 1 then
                                -- 目录只解析出一条：文档里只有这一章时整份文档就是本章； 拼了多章但 TOC 还没建全时，用「文档页数 / 章数」估，
                                -- 不要拿整份文档页数当本章页数（真机上就是「1 / 73」）。
                                local span = doc_span or #entries
                                if span and span > 1 then
                                    total = math.max(1, math.floor(pages / span + 0.5))
                                else
                                    total = pages - start_page + 1
                                end
                            end
                            if not total then
                                -- 末章：从本章起始页一直到文档末尾
                                total = pages - start_page + 1
                            end
                            if total < 1 then total = 1 end
                            local in_ch = pageno - start_page + 1
                            if in_ch < 1 then in_ch = 1 end
                            if in_ch > total then in_ch = total end
                            return logpick(pages_src, string.format("%d / %d", in_ch, total))
                        end
                    end
                    -- 目录还完全没建好（跳章首帧）：文档若拼了多章，用「页数/章数」估一章， 别直接拿整份文档页数当单章页数（真机：跳 174 章显示「1 / 73」）。
                    local span = doc_span or (#toc and #toc > 0 and #toc) or 1
                    if span > 1 and pages > span then
                        local avg = math.max(1, math.floor(pages / span + 0.5))
                        local ch_i = math.min(span, math.max(1, math.floor((pageno - 1) / avg) + 1))
                        local in_ch = pageno - (ch_i - 1) * avg
                        if in_ch < 1 then in_ch = 1 end
                        if in_ch > avg then in_ch = avg end
                        return logpick("estimate", string.format("%d / %d", in_ch, avg))
                    end
                    return logpick("raw", string.format("%d / %d", pageno, pages))
                end
                -- 非 xread 书：保持 KOReader 原生行为
                if footer.ui.pagemap and footer.ui.pagemap:wantsPageLabels() then
                    return ("%s / %s"):format(footer.ui.pagemap:getCurrentPageLabel(true),
                        footer.ui.pagemap:getLastPageLabel(true))
                end
                return ("%d / %d"):format(footer.pageno or 1, footer.pages or 1)
            end
            -- 底栏左侧章节名：跳章 / 换文档后 toc 可能还没重建， getTocTitleByPage 返回空串 → 底栏只剩右边页码（用户反馈的「只有右边没有左边」）。
            -- xread 的书用章节表兜底，保证左边永远有可读的章节名。
            ReaderFooter.textGeneratorMap.book_chapter = function(footer)
                -- 0.6.128：门控已移除，左侧章节名由 ReaderFooter 原生绘制。
                local is_xread = SHARED.txt_path and footer.ui and footer.ui.document
                    and footer.ui.document.file == SHARED.txt_path
                local title
                if is_xread then
                    -- 0.6.170（R4）：xread 书优先用章节表标题（与工具栏同一来源）。 原生 getTocTitleByPage 读的是正文 h2
                    -- 原文；源站标题繁简/异体字 与 API 标题不一致时，会出现页脚繁体、工具栏简体的错位。 0.6.178：移除 0.6.171/172
                    -- 的落点钉章（hold），理由见 _refreshFooterChapterNow 顶部注释：它会掩盖真实错章。
                    local tm = footer.ui and footer.ui.toc
                    if tm and not tm.toc and tm.fillToc then
                        guard(function() tm:fillToc() end)
                    end
                    local idx, idx_src
                    -- 0.6.175：文档第 1 页必然是 doc_first 那一章（HTML 从它开始拼）。 换文档瞬间 toc
                    -- 可能还是上一份的，pageChapterIndex 会算成旧章， 直接按 doc_first 定章最稳（真机就是「正文第175章、页尾第174章」）。
                    -- 0.6.176：只有「记账确实属于屏上这份文档」时才敢这么钉， 否则会把页脚永久锁在落点章（正文往后翻、页尾不动）。
                    -- 0.6.236：页码以文档为准（footer.pageno 会滞后一页甚至停在上一份文档， 那一页正好又命中「第 1 页 = doc_first」→
                    -- 页脚锁在上一章，正文却已到下一章）。
                    local dpg = (footer.ui and footer.ui.document
                        and footer.ui.document.getCurrentPage
                        and footer.ui.document:getCurrentPage()) or footer.pageno
                    if tonumber(dpg) == 1 and tonumber(SHARED.doc_first)
                        and (not SHARED.doc_path
                            or (footer.ui and footer.ui.document
                                and footer.ui.document.file == SHARED.doc_path)) then
                        idx, idx_src = tonumber(SHARED.doc_first), "first"
                    else
                        idx = pageChapterIndex(footer.ui, dpg, SHARED.chapters,
                            SHARED.doc_first, SHARED.doc_last) or SHARED.index or 1
                        idx_src = "calc"
                    end
                    local ch = (SHARED.chapters and SHARED.chapters[idx]) or {}
                    title = ch.title or ch.name
                    -- 0.6.176：页脚诊断（调试级别）。左侧章名/右侧页码对不上时，这一行 足以定位根因：记账过期(first/last 与 doc 不符)、TOC
                    -- 未建好(toc=0)、 页码滞后(pageno 与 doc 差一)。0.6.178 起不再有 hold 分支。
                    local toc_title, doc_name, toc_n = "", "-", 0
                    guard(function()
                        local ui = footer.ui
                        toc_title = ui.toc:getTocTitleByPage(dpg) or ""
                        doc_name = ui.document.file:match("[^/\\]+$") or doc_name
                        toc_n = (type(ui.toc.toc) == "table") and #ui.toc.toc or 0
                    end)
                    local function chapter_no(s)
                        return (tostring(s or ""):match("第%s*(%d+)%s*章"))
                    end
                    local n_title, n_toc = chapter_no(title), chapter_no(toc_title)
                    local verdict = "ok"
                    if n_title and n_toc and n_title ~= n_toc then verdict = "chapter_mismatch" end
                    local key = tostring(footer.pageno) .. "|" .. tostring(idx) .. "|" .. tostring(idx_src)
                    if Trace._diag_title_key ~= key then
                        Trace._diag_title_key = key
                        xlog("debug", "footer_title",
                            "pageno=%s pages=%s toc=%s idx=%s src=%s title=%s ttoc=%s first=%s last=%s doc=%s dpath=%s v=%s",
                            tostring(footer.pageno), tostring(footer.pages), tostring(toc_n),
                            tostring(idx), idx_src, tostring(title), tostring(toc_title),
                            tostring(SHARED.doc_first), tostring(SHARED.doc_last), doc_name,
                            tostring(SHARED.doc_path and SHARED.doc_path:match("[^/\\]+$") or "-"),
                            verdict)
                    end
                    -- 章号真的不一致时用「警告」再记一条：用户只开「正常」也能抓到失败
                    if verdict ~= "ok" then
                        xlog("warn", "footer_mismatch",
                            "pageno=%s idx=%s src=%s title=%s ttoc=%s doc=%s first=%s last=%s",
                            tostring(footer.pageno), tostring(idx), idx_src, tostring(title),
                            tostring(toc_title), doc_name,
                            tostring(SHARED.doc_first), tostring(SHARED.doc_last))
                    end
                end
                if not title or title == "" then
                    local ok_t, t = guard(function()
                        return footer.ui.toc:getTocTitleByPage(footer.pageno)
                    end)
                    if ok_t then title = t end
                end
                if not title or title == "" then title = _("正文") end
                local ok_f, fitted = guard(function()
                    return footer:getFittedText(title, footer.settings.book_chapter_max_width_pct)
                end)
                return ok_f and fitted or title
            end
        end
    end
    -- 底部状态栏改为：左对齐当前章节名 + 右对齐页码（1/11），不再显示进度条
    -- 浅拷贝：footer.settings 是 G_reader_settings 内部表的引用，直接改字段等于改用户全局配置
end

return M
