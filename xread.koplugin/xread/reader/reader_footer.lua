--
-- 原为 feature_quick_actions 里的 5 个 XRead 方法。它们只依赖 Context / SHARED /
-- UIManager / Plog 与自身设置，不需要持有整个 XRead，故按「模块函数 + self」下沉。
-- 语义完全保留：footerUpdate 仍是换文档窗口内的唯一出口，force 在 footer_gate
-- 期间一律降级为 false；两拍刷新、漫画补画的代次守卫都不变。
local Context = require("xread.core.context")
local SHARED = require("xread.core.shared")
local UIManager = require("ui/uimanager")
local Repaint = require("xread.uikit.repaint")
local Plog = require("xread.core.plog")
local Err = require("xread.core.err")
local Timer = require("xread.core.timer")
local Geom = require("ui/geometry")
local M = {}
local guard = Err.scope("ui", "footer.guard").safe
-- 页脚刷新区域（只含页尾条），传给 setDirty 的 refreshregion：
-- 旧调用 Repaint.setDirty(footer, "ui") 不带区域 ⇒ KOReader 按整屏刷新，
-- 每次页码/章节文字变化都整屏 ui 一闪（夜晚切换后翻页最明显）。
local function footer_region(footer)
    local r
    guard(function()
        if footer and footer.footer_content then
            r = footer.footer_content.dimen
        end
        if not r and footer then r = footer.dimen end
    end)
    return r
end
M.footerRegion = footer_region
-- 右端页码所在的小矩形；左端章节名/弹性空格不进入脏区，避免整条页尾闪烁。
local function footer_text_width(footer, text)
    local w = 0
    guard(function()
        local TextWidget = require("ui/widget/textwidget")
        local tw = TextWidget:new{
            text = tostring(text or ""),
            face = footer.footer_text_face,
            bold = footer.settings and footer.settings.text_font_bold == true,
        }
        w = tw:getSize().w
        tw:free()
    end)
    return w
end
local function footer_partial_region(footer, ...)
    local r = footer_region(footer)
    if not (r and r.w and r.w > 0 and r.h and r.h > 0) then return nil end
    local max_w = 0
    for i = 1, select("#", ...) do
        local w = footer_text_width(footer, select(i, ...))
        if w > max_w then max_w = w end
    end
    if max_w <= 0 then return nil end
    local pad, margin = 0, 0
    guard(function()
        local Screen = require("device").screen
        pad = Screen:scaleBySize(6)
        margin = tonumber(footer.horizontal_margin) or 0
    end)
    local width = math.min(r.w, max_w + pad * 2 + margin)
    if width <= 0 then return nil end
    return Geom:new{
        x = math.max(r.x or 0, (r.x or 0) + r.w - width),
        y = r.y or 0, w = math.max(1, width), h = r.h,
    }
end
M.footerPartialRegion = footer_partial_region
--- 重绘页尾（整条或单个局部脏区）。先 widgetRepaint 让 footer_content.dimen 稳定，
--- 再由调用方给出的 region 决定物理刷新范围；返回 true 表示已成功上屏标脏。
function M.repaintFooter(footer, region)
    if not footer then return false end
    local ok = guard(function()
        UIManager:widgetRepaint(footer, 0, 0)
        Repaint.setDirty(footer, "ui", region or footer_region(footer))
    end)
    return ok == true
end
--- 最近一次页尾刷新的局部区域（nil 表示整条/未记录）。
function M.lastRegion(footer)
    return footer and footer._xread_last_footer_region or nil
end
--- 比较更新前后的页尾文本：只有右侧页码尾段变化（章节名等前缀不变）才返回
--- 右端页码脏区；章节变化/解析不到填充空格返回 nil，由调用方整条页尾刷。
function M.partialRegionForTextChange(footer, old_text, new_text)
    local function split(text)
        local s = tostring(text or "")
        local i = s:find("    ", 1, true)
        if not i then return nil end
        local prefix, tail = s:sub(1, i - 1), s:sub(i):gsub("^ +", "")
        if prefix == "" or tail == "" then return nil end
        return prefix, tail
    end
    local op, ot = split(old_text)
    local np, nt = split(new_text)
    if op and np and op == np and ot ~= nt then
        return footer_partial_region(footer, ot, nt)
    end
    return nil
end
--
-- 背景（「页尾页码先于正文出现」的机制）：
--   KOReader 的 footer:updateFooterText(true) 在 force_repaint 分支里做的是
--     UIManager:widgetRepaint(self.view.footer, 0, 0)
--     UIManager:setDirty(nil, "ui", self.footer_content.dimen)   -- 只含页尾区域
--   即「单独重绘页尾 + 立即局部刷」。正文的像素则由 ReaderView 的整屏刷新产生，
--   两者是两条独立的刷新链，没有共同事务边界。
--   换章走 switchDocument，新文档在 ReaderUI:init 阶段就已经把 footer.pageno /
--   pages 更新成新值（ReaderReady → ReaderFooter:onReaderReady / onPageUpdate），
--   而正文要等 UIManager:show 之后的整屏帧 + settle 补刷才落地。
--   此时任何一次 force 刷都会把「新页码」单独画到屏上，正文区域因未被刷新
--   仍保留上一章的像素 —— 表现就是「页码先出现、正文还是上一章」。
--
-- 因此所有页尾刷新都走这里：
--   · 换文档窗口内（SHARED.tasks.footer_gate）一律降级为 false：只更新文本与布局，
--     不单独刷；文本由随后的整屏刷（settle 0.35s / 1.1s）带出来。
-- 返回值：本次是否真的执行了「强制重绘页尾」。
function M.footerUpdate(self, force)
    local footer = Context.current(self) and Context.current(self).view and Context.current(self).view.footer
    if not footer or not footer.updateFooterText then return false end
    if force and SHARED.tasks:get("footer_gate") then force = false end
    local ok = guard(function() footer:updateFooterText(force) end)
    return ok and force and true or false
end
-- 根因：换文档落点后 footer.pageno 与新 TOC 不是同一帧就绪，
-- 落点又常常还是第 1 页（和旧文档页码相同）→ 原生 onPageUpdate 不触发，
-- 页脚文本没有重算，就保留了旧文档那一章的标题。
-- 这里在落点后强制重算一次文本（必要时再补一次），不依赖翻页事件。
function M.refreshChapterNow(self, idx)
    -- 换章时触发方常常是「旧插件实例」（Context.current(self) 还指向已拆掉的 ReaderUI），
    -- 那样拿到的 footer 是死的、重算等于没做（真机：新章正文已出、页尾还是上一章，
    -- 翻一页才恢复）。优先用 SHARED.runtime.ui，只有它才跟着新文档走。
    local ui = Context.current(self)
    if not (ui and ui.document and SHARED.session:get("txt_path") == ui.document.file) then
        ui = SHARED.runtime:get("ui")
    end
    local doc = ui and ui.document
    if not (doc and doc.file and SHARED.session:get("txt_path") == doc.file) then return end
    local footer = ui.view and ui.view.footer
    if not (footer and footer.updateFooterText) then return end
    -- 换文档后 footer.pages 可能还停在旧文档/重排瞬间的值（真机：跳章后页脚
    -- 显示「1 / 2」而不是「1 / 30」），这里按新文档的真实页数纠正一次。
    guard(function()
        local pc = tonumber(doc.getPageCount and doc:getPageCount())
        if pc and pc > 0 and footer.pages ~= pc then
            footer.pages = pc
            if footer.progress_bar then footer.progress_bar.last = pc end
        end
    end)
    -- 那套补丁是给「页脚拿不到正确页码→章节」打的止血针：同一文件同一页 2s 内
    -- 页码以 doc:getCurrentPage() 为准，钉章只会掩盖真实错误（用户实测：
    -- 正文 488、页尾 486 被锁死不动，正是这层保护在生效）。这里彻底移除。
    guard(function() footer:updateFooterText(true) end)
    guard(function() Repaint.setDirty(footer, "ui", footer_region(footer)) end)
    -- 能分清「落点那几拍重算没跑」还是「跑了但算错」。
    guard(function()
        local dname = doc and doc.file and doc.file:match("[^/\\]+$") or "-"
        Plog.dlogd("footer_refresh", "pageno=%s idx=%s land=%s pages=%s first=%s last=%s doc=%s gate=%s",
            tostring(footer.pageno), tostring(SHARED.session:get("index")), tostring(idx), tostring(footer.pages),
            tostring(SHARED.session:get("doc_first")), tostring(SHARED.session:get("doc_last")), dname,
            tostring(SHARED.tasks:get("footer_gate") and 1 or 0))
    end)
    if os.getenv("XREAD_DIAG") == "1" then
        guard(function()
            local t = ""
            guard(function() t = footer:genFooterText() or "" end)
            local pcd = 0
            guard(function() pcd = doc:getPageCount() end)
            print(string.format("[XREAD_DIAG] footer_refresh pageno=%s idx=%s pages=%s docpages=%s first=%s last=%s text=%s",
                tostring(footer.pageno), tostring(SHARED.session:get("index")), tostring(footer.pages),
                tostring(pcd), tostring(SHARED.session:get("doc_first")), tostring(SHARED.session:get("doc_last")), tostring(t)))
        end)
    end
end
function M.refreshChapterSoon(self, index)
    -- 多拍是为了等 TOC 稳定，但也在反复重写页脚、制造刷新抖动；
    -- 页脚章节名已由「屏上文档 TOC」直接算出，落点第 1 页有 doc_first 兜底，
    -- 章内总页数在 TOC 建好后由下一次翻页/1.2s 补拍自然收敛，两拍足够。
    guard(function() M.refreshChapterNow(self, index) end)
    Timer.fire("footer", 1.2, function()
        guard(function() M.refreshChapterNow(self, index) end)
    end, Timer.book_scope())
end
-- CBZ 是图片文档，开书落点常常就是「本话最后一页」（pageno=pages），不会触发
-- PageUpdate/PosUpdate；原生页脚又因为换文档门控只更新文本不单独重绘。
-- 真机日志能对上：footer_page 已经生成 "12 / 12"，但整段没有 footer_paint。
-- 这里在门控解除后显式强制画一次，只在漫画文档生效，不改变小说路径。
function M.forceComicFooterPaint(self, reason)
    if SHARED.services.settings_log.getSetting(self, "reader_footer", "1") == "0" then
        Plog.dlogd("footer_paint", "skip reason=%s why=reader_footer_off", tostring(reason))
        return false
    end
    local ui = Context.current(self)
    if not (ui and ui.document and SHARED.session:get("txt_path") == ui.document.file) then
        ui = SHARED.runtime:get("ui")
    end
    local doc = ui and ui.document
    if not (doc and doc.file and SHARED.session:get("txt_path") == doc.file) then
        Plog.dlogd("footer_paint", "skip reason=%s why=doc_mismatch txt=%s doc=%s",
            tostring(reason), tostring(SHARED.session:get("txt_path")), tostring(doc and doc.file))
        return false
    end
    -- 以屏上文档扩展名为准：switchDocument 期间 SHARED.session.is_comic 可能被
    -- 下一轮 openBook 提前清掉，但 .cbz 文档仍是漫画。
    if not (tostring(doc.file):match("%.cbz$") or SHARED.session:get("is_comic")) then
        Plog.dlogd("footer_paint", "skip reason=%s why=not_comic", tostring(reason))
        return false
    end
    local footer = ui.view and ui.view.footer
    if not (footer and footer.updateFooterText) then
        Plog.dlogd("footer_paint", "skip reason=%s why=no_footer", tostring(reason))
        return false
    end
    guard(function()
        local pageno = doc.getCurrentPage and doc:getCurrentPage()
        if pageno and footer.pageno ~= pageno then footer.pageno = pageno end
    end)
    -- 1.3s / 2.6s 两拍原先无条件各 force 一次（updateFooterText(true) 内部
    -- 先 widgetRepaint 再 setDirty("ui")），e-ink 上首帧落地后又白闪两次。
    -- 这里按「文档 + 页码 + 总页 + 页脚文本」的签名判断：同一内容只画一次；
    -- 期间若页码/页脚文本变了，签名随之改变，该拍照常重画。
    -- scheduleComicFooterPaint 每次打开会清空签名，保证 1.3s 第一拍必画。
    local sig
    guard(function()
        local text = "-"
        if type(footer.genFooterText) == "function" then
            text = tostring(footer:genFooterText() or "-")
        end
        sig = tostring(doc.file) .. "|" .. tostring(footer.pageno) .. "|"
            .. tostring(footer.pages) .. "|" .. text
    end)
    if sig and self._comic_footer_paint_sig == sig then
        Plog.dlogd("footer_paint", "skip reason=%s why=unchanged", tostring(reason))
        return false
    end
    if sig then self._comic_footer_paint_sig = sig end
    guard(function() footer:updateFooterText(true) end)
    -- updateFooterText(true) 内部会 widgetRepaint + setDirty；再补一次 footer 区域
    -- （只含页尾条，不整屏），防止 footer_content.dimen 尚未建立时那一帧被丢掉。
    guard(function() Repaint.setDirty(footer, "ui", footer_region(footer)) end)
    Plog.dlog("footer_paint", "force reason=%s pageno=%s pages=%s doc=%s",
        tostring(reason), tostring(footer.pageno), tostring(footer.pages),
        tostring(doc.file and doc.file:match("[^/\\]+$") or "-"))
    return true
end
--- 漫画打开后按「门控解除 + 首帧 settle」补画两次页脚。
--- 由 openIt 直接调用：onReaderReady 在 switchDocument 复用旧实例时不一定触发，
--- 但 openIt 一定是每次漫画打开的必经点。
function M.scheduleComicFooterPaint(self, reason)
    local gen = (self._comic_footer_paint_gen or 0) + 1
    self._comic_footer_paint_gen = gen
    -- 2.6s settle 拍只有在内容变了时才重画（见 forceComicFooterPaint）。
    self._comic_footer_paint_sig = nil
    Plog.dlogw("footer_paint", "schedule reason=%s gen=%d", tostring(reason), gen)
    for _, delay in ipairs({ 1.3, 2.6 }) do
        Timer.fire("footer", delay, function()
            if self._comic_footer_paint_gen ~= gen then return end
            guard(function()
                M.forceComicFooterPaint(self, reason .. "@" .. tostring(delay))
            end)
        end, Timer.book_scope())
    end
end
return M
