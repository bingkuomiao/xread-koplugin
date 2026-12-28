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
function M.repaintFooter(footer, region)
    if not footer then return false end
    local ok = guard(function()
        UIManager:widgetRepaint(footer, 0, 0)
        Repaint.setDirty(footer, "ui", region or footer_region(footer))
    end)
    return ok == true
end
function M.lastRegion(footer)
    return footer and footer._xread_last_footer_region or nil
end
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
function M.footerUpdate(self, force)
    local footer = Context.current(self) and Context.current(self).view and Context.current(self).view.footer
    if not footer or not footer.updateFooterText then return false end
    if force and SHARED.tasks:get("footer_gate") then force = false end
    local ok = guard(function() footer:updateFooterText(force) end)
    return ok and force and true or false
end
function M.refreshChapterNow(self, idx)
    local ui = Context.current(self)
    if not (ui and ui.document and SHARED.session:get("txt_path") == ui.document.file) then
        ui = SHARED.runtime:get("ui")
    end
    local doc = ui and ui.document
    if not (doc and doc.file and SHARED.session:get("txt_path") == doc.file) then return end
    local footer = ui.view and ui.view.footer
    if not (footer and footer.updateFooterText) then return end
    guard(function()
        local pc = tonumber(doc.getPageCount and doc:getPageCount())
        if pc and pc > 0 and footer.pages ~= pc then
            footer.pages = pc
            if footer.progress_bar then footer.progress_bar.last = pc end
        end
    end)
    guard(function() footer:updateFooterText(true) end)
    guard(function() Repaint.setDirty(footer, "ui", footer_region(footer)) end)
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
    guard(function() M.refreshChapterNow(self, index) end)
    Timer.fire("footer", 1.2, function()
        guard(function() M.refreshChapterNow(self, index) end)
    end, Timer.book_scope())
end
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
    guard(function() Repaint.setDirty(footer, "ui", footer_region(footer)) end)
    Plog.dlog("footer_paint", "force reason=%s pageno=%s pages=%s doc=%s",
        tostring(reason), tostring(footer.pageno), tostring(footer.pages),
        tostring(doc.file and doc.file:match("[^/\\]+$") or "-"))
    return true
end
function M.scheduleComicFooterPaint(self, reason)
    local gen = (self._comic_footer_paint_gen or 0) + 1
    self._comic_footer_paint_gen = gen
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
