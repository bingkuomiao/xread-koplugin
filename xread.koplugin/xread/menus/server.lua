-- xread.koplugin/xread/menus/server.lua
local Safe = require("xread.core.err").scope("server")
local UIManager = require("ui/uimanager")
local Menu = require("ui/widget/menu")
local Device = require("device")
local Screen = require("device").screen
local util = require("util")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template
local MessageBox = require("xread.panels.message_box")
local Repaint = require("xread.uikit.repaint")
local M = {}
local function split_address(addr)
    local s = tostring(addr or ""):gsub("%s", ""):gsub("：", ":"):gsub("／", "/")
    s = s:gsub("^%a[%w+.-]*://", "")
    s = s:gsub("#.*$", "")
    local hostport, rest = s:match("^([^/]*)(/.*)$")
    local path = ""
    if hostport then
        path = tostring(rest or ""):gsub("^/+", ""):gsub("/+$", "")
    else
        hostport = s
    end
    local raw = tostring(hostport or "")
    local host, port = raw:match("^(%[[^%]]+%]):(%d+)$")
    if not host then
        host = raw:match("^(%[[^%]]+%])$")
        port = ""
    end
    if not host then
        host, port = raw:match("^([^:]+):(%d+)$")
        if not host then host = raw:match("^([^:]+)$") or ""; port = "" end
    end
    return host, tostring(port or ""), path
end
M.split_address = split_address
local function home_scope_alive()
    local LC = package.loaded["xread.core.lifecycle"]
    if LC and type(LC.current) == "function" then
        local sc = LC.current("home")
        if sc then
            return sc, function()
                return type(LC.alive) ~= "function" or LC.alive(sc)
            end
        end
    end
    return nil, function() return true end
end
function M.setup(env)
    local XRead = env.XRead
    local readable_error = env.readable_error
    local display_address = env.display_address
    local SHARED, api = env.SHARED, {}
    local PAGE_MODES = env.PAGE_MODES
    function api.showPageManage(self)
        local cur = SHARED.services.page_mode.currentPageMode(self)
        local items = {}
        for key, mode in pairs(PAGE_MODES) do
            items[#items + 1] = {
                key = key,
                label = mode.label,
                desc = mode.desc,
                selected = key == cur,
            }
        end
        table.sort(items, function(a, b)
            if (a.key == "default") ~= (b.key == "default") then return a.key == "default" end
            return a.key < b.key
        end)
        local rows = {}
        for _idx, it in ipairs(items) do
            local prefix = it.selected and _("● ") or _("○ ")
            rows[#rows + 1] = {
                label = prefix .. it.label,
                callback = function()
                    SHARED.services.settings_log.saveSetting(self, "page_mode", it.key)
                    Safe.safe(function() SHARED.services.page_mode.setupCenterTap(self) end)   -- 阅读中即时生效
                end,
            }
        end
        SHARED.services.menu_entries.showMoreListPanel(self, _("翻页管理"), rows, {
            hint = _("四种翻页分区方案，点条目选择；中间一排即呼出阅读工具栏。选中后立即生效。"),
        })
    end
    function api.showServerManage(self)
        local FormPanel = require("xread.panels.form_panel")
        local draft = self._server_draft
        if not draft then
            local ip, port = api.serverAddressParts(self)
            draft = {
                ip = tostring(ip or ""),
                port = tostring(port or ""),
            }
            self._server_draft = draft
        end
        self._form_panel_dialog = FormPanel.show{
            title = _("地址管理"),
            draft = draft,
            fields = {
                { key = "ip", label = _("服务端地址") },
                { key = "port", label = _("服务端端口") },
            },
            hints = {
                T(_("当前地址：%1"), tostring(SHARED.services.settings_log.getSetting(self, "address", "") or "")),
            },
            reopen = function() api.showServerManage(self) end,
            on_save = function(d) if api.applyServerAddress(self, d.ip, d.port) == false then return false end self._server_draft = nil; return true end,
            on_after_close = function()
                self._server_draft = nil
                SHARED.services.backend.flushConnStatus(self, "server_page")
            end,
        }
    end
    function api.showShelfManage(self)
        local Backend = SHARED.services.backend
        local sc, alive = home_scope_alive()
        SHARED.services.backend.withBackend(self, function()
            if not alive() then return end
            local auth_epoch = Backend.currentAuthEpoch(self)
            Backend.ensureLoginAsync(self, function(ok_login)
                if not alive() or not Backend.isAuthEpoch(self, auth_epoch) or not ok_login then return end
                local function on_done(ok, data, err)
                    if not alive() or not Backend.isAuthEpoch(self, auth_epoch) then return end
                    local books = type(data) == "table" and data.books or nil
                    local books_err = type(data) == "table" and data.err or (not ok and err or nil)
                    if not ok or type(books) ~= "table" then
                        local why = readable_error(tostring(books_err or books or ""))
                        SHARED.services.feedback.showInfo(self, { title = _("获取书架失败"), msg = why })
                        return
                    end
                    if #books == 0 then
                        SHARED.services.feedback.showInfo(self, _("书架为空"))
                        return
                    end
                    api._showShelfManageDialog(self, books, {}, 1)
                end
                local task, task_err = Backend.clientTask(self, "shelf.manage.list", function(c)
                    local ok_get, books = Safe.safe(function() return c:getBookshelf() end)
                    return { ok = ok_get and type(books) == "table",
                        books = ok_get and type(books) == "table" and books or nil,
                        err = ok_get and nil or tostring(books or "") }
                end, on_done, { timeout = 20, scope = sc })
                if not task and task_err ~= "unavailable" then on_done(false, nil, task_err or "无法启动后台任务") end
            end, { scope = sc })
        end)
    end
    function api._showShelfManageDialog(self, books, selected, page)
        if self._shelf_manage_dialog then
            Safe.safe(function() Repaint.close(self._shelf_manage_dialog) end)
            self._shelf_manage_dialog = nil
        end
        local owner = self
        local home_sc, home_alive = home_scope_alive()
        local VerticalGroup = require("ui/widget/verticalgroup")
        local HorizontalGroup = require("ui/widget/horizontalgroup")
        local HorizontalSpan = require("ui/widget/horizontalspan")
        local FrameContainer = require("ui/widget/container/framecontainer")
        local CenterContainer = require("ui/widget/container/centercontainer")
        local InputContainer = require("ui/widget/container/inputcontainer")
        local TextBoxWidget = require("ui/widget/textboxwidget")
        local TextWidget = require("ui/widget/textwidget")
        local LineWidget = require("ui/widget/linewidget")
        local Button = require("ui/widget/button")
        local GestureRange = require("ui/gesturerange")
        local Font = require("ui/font")
        local Blitbuffer = require("ffi/blitbuffer")
        local Geom = require("ui/geometry")
        local sw, sh = Screen:getWidth(), Screen:getHeight()
        local W = math.min(sw - 80, 760)
        local pad = math.floor(sw * 0.03)
        local inner_w = W - pad * 2
        local face_title = Font:getFace("cfont", 24)
        local face_row = Font:getFace("cfont", 19)
        local face_hint = Font:getFace("smallinfofont", 14)
        local row_h = Screen:scaleBySize(48)
        local btn_h = Screen:scaleBySize(44)
        local rows_per_page = 12
        local page_count = math.max(1, math.ceil(#books / rows_per_page))
        if page < 1 then page = 1 end
        if page > page_count then page = page_count end
        local dialog  -- forward
        local dialog_closed = false
        local function markClosed()
            dialog_closed = true
            if owner._shelf_manage_dialog == dialog then owner._shelf_manage_dialog = nil end
        end
        local function closeDialog()
            if dialog_closed then return end
            dialog_closed = true
            if dialog then Safe.safe(function() Repaint.close(dialog) end) end
            if owner._shelf_manage_dialog == dialog then owner._shelf_manage_dialog = nil end
        end
        local function dialog_alive()
            return not dialog_closed and home_alive()
                and dialog ~= nil and owner._shelf_manage_dialog == dialog
        end
        local refresh, hint_tb, page_label, prev_btn, next_btn
        local BookRow = InputContainer:extend{
            text = nil, checked = false, width = nil, height = nil, callback = nil,
        }
        function BookRow:init()
            local hpad = Screen:scaleBySize(12)
            local mark_w = Screen:scaleBySize(46)
            local mark = TextWidget:new{
                text = self.checked and _("☑") or _("☐"),
                face = face_row, bold = true,
                fgcolor = Blitbuffer.COLOR_BLACK,
                max_width = mark_w,
            }
            local tw = TextWidget:new{
                text = self.text,
                face = face_row,
                fgcolor = Blitbuffer.COLOR_BLACK,
                max_width = self.width - hpad * 2 - mark_w,
            }
            self.frame = FrameContainer:new{
                bordersize = 0, margin = 0,
                background = self.checked and Blitbuffer.COLOR_GRAY_E or Blitbuffer.COLOR_WHITE,
                padding = 0,
                padding_left = hpad, padding_right = hpad,
                width = self.width, height = self.height,
                CenterContainer:new{
                    dimen = Geom:new{ w = self.width - 2 * hpad, h = self.height },
                    HorizontalGroup:new{
                        align = "center", mark,
                        HorizontalSpan:new{ width = Screen:scaleBySize(8) },
                        tw,
                    },
                },
            }
            self[1] = self.frame
            self.mark_widget = mark
            self.dimen = Geom:new{ w = self.width, h = self.height }
            self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = self.dimen } } }
        end
        function BookRow:setChecked(checked)
            self.checked = checked == true
            if self.mark_widget then
                self.mark_widget:setText(self.checked and _("☑") or _("☐"))
            end
            if self.frame then
                self.frame.background = self.checked and Blitbuffer.COLOR_GRAY_E or Blitbuffer.COLOR_WHITE
            end
        end
        function BookRow:onTap()
            if self.callback then self.callback() end
            return true
        end
        local sel_count = 0
        for _ in pairs(selected) do sel_count = sel_count + 1 end
        local rows = VerticalGroup:new{ align = "left" }
        hint_tb = TextBoxWidget:new{
            text = T(_("已选 %1 本 · 第 %2 / %3 页"), sel_count, page, page_count)
                .. _("　点条目勾选/取消；点卡片外或「返回」关闭"),
            face = face_hint, width = inner_w, fgcolor = Blitbuffer.COLOR_GRAY_6,
        }
        local function updateHint()
            local n = 0
            for _ in pairs(selected) do n = n + 1 end
            hint_tb:setText(T(_("已选 %1 本 · 第 %2 / %3 页"), n, page, page_count)
                .. _("　点条目勾选/取消；点卡片外或「返回」关闭"))
        end
        local function fillPage(new_page)
            page = math.max(1, math.min(page_count, new_page or page))
            rows:clear()
            local first = (page - 1) * rows_per_page + 1
            local last = math.min(#books, first + rows_per_page - 1)
            for i = first, last do
                local book = books[i]
                local url = tostring(book.bookUrl or book.name or i)
                local row
                row = BookRow:new{
                    text = (book.name or "?") .. "　" .. (book.author or ""),
                    checked = selected[url] == true,
                    width = inner_w, height = row_h,
                    callback = function()
                        selected[url] = not selected[url]
                        row:setChecked(selected[url] == true)
                        updateHint()
                        if dialog then Repaint.setDirty(dialog, Repaint.panel_mode()) end
                    end,
                }
                rows[#rows + 1] = row
            end
            for _i = last - first + 2, rows_per_page do
                rows[#rows + 1] = VerticalSpan:new{ width = row_h }
            end
            rows:resetLayout()
            page_label:setText(tostring(page) .. " / " .. tostring(page_count))
            if page > 1 then prev_btn:enable() else prev_btn:disable() end
            if page < page_count then next_btn:enable() else next_btn:disable() end
            updateHint()
        end
        refresh = function(new_page)
            local target = new_page or page
            if target < 1 or target > page_count or target == page then return end
            fillPage(target)
            if dialog then Repaint.setDirty(dialog, Repaint.panel_mode()) end
        end
        local function doDelete()
            local urls = {}
            local by_url = {}
            for i, book in ipairs(books) do
                local url = tostring(book.bookUrl or book.name or i)
                by_url[url] = book
                if selected[url] then urls[#urls + 1] = url end
            end
            if #urls == 0 then SHARED.services.feedback.showInfo(self, _("先勾选要删除的书")); return end
            MessageBox.confirm{
                title = _("删除书籍"),
                msg = T(_("删除所选 %1 本书？"), #urls),
                note = _("服务器上的书、缓存和进度都会删除，无法撤销。"),
                ok_text = _("删除"),
                callback = function(ok)
                    if not ok or not dialog_alive() then return end
                    local Backend = SHARED.services.backend
                    local auth_epoch = Backend.currentAuthEpoch(self)
                    local function on_done(task_ok, data, err)
                        if not Backend.isAuthEpoch(self, auth_epoch) then return end
                        if type(data) ~= "table" then
                            if dialog_alive() then SHARED.services.feedback.showInfo(self, { title = _("删除失败"), msg = readable_error(tostring(err or "")) }) end
                            return
                        end
                        local fail_n = tonumber(data.fail_n) or 0
                        if fail_n > 0 and dialog_alive() then SHARED.services.feedback.showInfo(self, T(_("删除失败 %1 本"), fail_n)) end
                        local local_before = nil
                        Safe.safe(function() local_before = self.meta_cache:getShelf(nil) end)
                        Safe.safe(function() self.meta_cache:clearShelf() end)
                        if type(data.shelf) == "table" and #data.shelf > 0 then
                            Safe.safe(function()
                                local fresh = self.meta_cache:mergeShelf(data.shelf, local_before) or data.shelf
                                self.meta_cache:putShelf(fresh)
                            end)
                        end
                        self._home_refresh_at = 0
                        if not dialog_alive() then return end
                        closeDialog()
                        api.showShelfManage(self)
                    end
                    Backend.ensureLoginAsync(self, function(ok_login)
                        if not dialog_alive() or not Backend.isAuthEpoch(self, auth_epoch) or not ok_login then return end
                        local batch_del = {}
                        for _ui, url in ipairs(urls) do batch_del[#batch_del + 1] = by_url[url] end
                        local task, task_err = Backend.clientTask(self, "shelf.manage.delete", function(c)
                            local ok_n, fail_n = 0, 0
                            if #batch_del == 1 then
                                local okd = Safe.safe(function() c:deleteBook(batch_del[1]) end)
                                if okd then ok_n = 1 else fail_n = 1 end
                            else
                                local okd, deleted = Safe.safe(function() return c:deleteBooks(batch_del) end)
                                if okd then
                                    ok_n = tonumber(deleted) or #batch_del
                                    fail_n = math.max(0, #batch_del - ok_n)
                                else
                                    fail_n = #batch_del
                                end
                            end
                            local ok_f, fresh = Safe.safe(function() return c:getBookshelf() end)
                            return { ok_n = ok_n, fail_n = fail_n,
                                shelf = (ok_f and type(fresh) == "table") and fresh or nil }
                        end, on_done, { timeout = 30, scope = home_sc })
                        if not task and task_err ~= "unavailable" then on_done(false, nil, task_err or "无法启动后台任务") end
                    end, { scope = home_sc })
                end,
            }
        end
        local function doMoveGroup()
            local targets = {}
            local by_url = {}
            for i, book in ipairs(books) do
                local url = tostring(book.bookUrl or book.name or i)
                by_url[url] = book
                if selected[url] then targets[#targets + 1] = book end
            end
            if #targets == 0 then SHARED.services.feedback.showInfo(self, _("先勾选要移动的书")); return end
            SHARED.services.backend.withBackend(self, function()
                if not dialog_alive() then return end
                local Backend = SHARED.services.backend
                local auth_epoch = Backend.currentAuthEpoch(self)
                Backend.ensureLoginAsync(self, function(ok_login)
                    if not dialog_alive() or not Backend.isAuthEpoch(self, auth_epoch) or not ok_login then return end
                    local function on_done(task_ok, data, err)
                        if not dialog_alive() or not Backend.isAuthEpoch(self, auth_epoch) then return end
                        local groups = type(data) == "table" and data.groups or nil
                        local groups_err = type(data) == "table" and data.err or (not task_ok and err or nil)
                        if not task_ok or type(groups) ~= "table" then
                            local why = readable_error(tostring(groups_err or groups or ""))
                            SHARED.services.feedback.showInfo(self, { title = _("获取分组失败"), msg = why })
                            return
                        end
                        local items = {
                            { text = _("未分组"), group_id = "" },
                        }
                        for _, g in ipairs(groups) do
                            items[#items + 1] = {
                                text = tostring(g.groupName or g.name or g.groupId),
                                group_id = tostring(g.groupId or g.id or ""),
                            }
                        end
                        for _it, it in ipairs(items) do
                            local gid = it.group_id
                            it.callback = function()
                                if not dialog_alive() then return end
                                local MoveBackend = SHARED.services.backend
                                local move_epoch = MoveBackend.currentAuthEpoch(self)
                                local batch = {}
                                for _ti, b in ipairs(targets) do
                                    local nb = util.tableDeepCopy(b) or b
                                    nb.group = gid
                                    batch[#batch + 1] = nb
                                end
                                MoveBackend.ensureLoginAsync(self, function(ok_move_login)
                                    if not dialog_alive() or not MoveBackend.isAuthEpoch(self, move_epoch) or not ok_move_login then return end
                                    local task, task_err = MoveBackend.clientTask(self, "shelf.manage.move", function(c)
                                        local ok_m = Safe.safe(function() return c:batchBooks(batch, "upsert") end)
                                        if not ok_m then return { okm = false } end
                                        local ok_f, fresh = Safe.safe(function() return c:getBookshelf() end)
                                        return { okm = true,
                                            shelf = (ok_f and type(fresh) == "table") and fresh or nil }
                                    end, function(ok_task, data_m, err_m)
                                        if not home_alive() or not MoveBackend.isAuthEpoch(self, move_epoch) then return end
                                        local okm = type(data_m) == "table" and data_m.okm == true
                                        if not okm then SHARED.services.feedback.showInfo(self, T(_("移动失败 %1 本"), #batch)) return end
                                        if type(data_m.shelf) == "table" then
                                            Safe.safe(function()
                                                local before = self.meta_cache:getShelf(nil)
                                                local fresh = self.meta_cache:mergeShelf(data_m.shelf, before) or data_m.shelf
                                                self.meta_cache:putShelf(fresh)
                                            end)
                                            self._home_refresh_at = 0
                                        end
                                        if dialog_alive() then Safe.safe(MessageBox.toast, T(_("已移动 %1 本"), #batch), 2) end
                                    end, { timeout = 30, scope = home_sc })
                                    if not task and task_err ~= "unavailable" then SHARED.services.feedback.showInfo(self, T(_("移动失败 %1 本"), #batch)) end
                                end, { scope = home_sc })
                            end
                        end
                        UIManager:show(Menu:new{
                            title = T(_("移动 %1 本到分组"), #targets),
                            item_table = items,
                            width = Screen:getWidth(),
                            height = Screen:getHeight(),
                        })
                    end
                    local task, task_err = Backend.clientTask(self, "shelf.manage.groups", function(c)
                        local okg, groups = Safe.safe(function() return c:getBookGroups() end)
                        return { ok = okg and type(groups) == "table",
                            groups = okg and type(groups) == "table" and groups or nil,
                            err = okg and nil or tostring(groups or "") }
                    end, on_done, { timeout = 20, scope = home_sc })
                    if not task and task_err ~= "unavailable" then on_done(false, nil, task_err or "无法启动后台任务") end
                end, { scope = home_sc })
            end)
        end
        local del_btn = Button:new{
            text = _("删除所选"), width = (inner_w - Screen:scaleBySize(20)) / 2, height = btn_h,
            text_font_size = 17, bordersize = 1, radius = 6,
            callback = function() doDelete() end,
        }
        local move_btn = Button:new{
            text = _("移动分组"), width = (inner_w - Screen:scaleBySize(20)) / 2, height = btn_h,
            text_font_size = 17, bordersize = 1, radius = 6,
            callback = function() doMoveGroup() end,
        }
        prev_btn = Button:new{
            text = _("上一页"), width = Screen:scaleBySize(120), height = btn_h,
            text_font_size = 15, bordersize = 1, radius = 6,
            enabled = page > 1,
            callback = function() refresh(page - 1) end,
        }
        next_btn = Button:new{
            text = _("下一页"), width = Screen:scaleBySize(120), height = btn_h,
            text_font_size = 15, bordersize = 1, radius = 6,
            enabled = page < page_count,
            callback = function() refresh(page + 1) end,
        }
        page_label = TextWidget:new{
            text = tostring(page) .. " / " .. tostring(page_count),
            face = face_row, fgcolor = Blitbuffer.COLOR_BLACK,
        }
        fillPage(page)
        local back_btn = Button:new{
            text = _("返回"), width = Screen:scaleBySize(100), height = btn_h,
            text_font_size = 15, bordersize = 1, radius = 6,
            callback = function()
                closeDialog()
            end,
        }
        local frame = FrameContainer:new{
            bordersize = 2, color = Blitbuffer.COLOR_BLACK,
            background = Blitbuffer.COLOR_WHITE, radius = 8,
            padding = pad, margin = 0,
            VerticalGroup:new{
                align = "left",
                TextBoxWidget:new{
                    text = _("书架管理"), face = face_title, bold = true,
                    width = inner_w, fgcolor = Blitbuffer.COLOR_BLACK,
                },
                HorizontalSpan:new{ width = Screen:scaleBySize(10) },
                hint_tb,
                HorizontalSpan:new{ width = Screen:scaleBySize(10) },
                LineWidget:new{ dimen = Geom:new{ w = inner_w, h = 1 }, background = Blitbuffer.COLOR_GRAY_D },
                HorizontalSpan:new{ width = Screen:scaleBySize(10) },
                rows,
                HorizontalSpan:new{ width = Screen:scaleBySize(12) },
                CenterContainer:new{
                    dimen = Geom:new{ w = inner_w, h = btn_h },
                    HorizontalGroup:new{ del_btn, HorizontalSpan:new{ width = Screen:scaleBySize(20) }, move_btn },
                },
                HorizontalSpan:new{ width = Screen:scaleBySize(10) },
                CenterContainer:new{
                    dimen = Geom:new{ w = inner_w, h = btn_h },
                    HorizontalGroup:new{
                        back_btn,
                        HorizontalSpan:new{ width = Screen:scaleBySize(24) },
                        prev_btn,
                        HorizontalSpan:new{ width = Screen:scaleBySize(16) },
                        page_label,
                        HorizontalSpan:new{ width = Screen:scaleBySize(16) },
                        next_btn,
                    },
                },
            },
        }
        local fsize = frame:getSize()
        local fw = math.min(sw, (fsize and tonumber(fsize.w)) or W)
        local fh = math.min(sh, (fsize and tonumber(fsize.h)) or sh)
        local card_rect = Geom:new{
            x = math.max(0, math.floor((sw - fw) / 2)),
            y = math.max(0, math.floor((sh - fh) / 2)),
            w = fw, h = fh,
        }
        local DialogClass = InputContainer:extend{}
        function DialogClass:init()
            self.dimen = Geom:new{ w = sw, h = sh }
            if Device:hasKeys() then
                self.key_events = { Close = { { Device.input.group.Back } } }
            end
            self.ges_events = {}
            self[1] = CenterContainer:new{ dimen = Geom:new{ w = sw, h = sh }, frame }
        end
        function DialogClass:onClose()
            Repaint.close(self)   -- 0.6.132：close 自带 full
            markClosed()
            return true
        end
        function DialogClass:onGesture(ges)
            if ges and ges.ges == "tap" then
                return self:onTap(nil, ges)
            end
            return false
        end
        function DialogClass:onTap(_arg, ges)
            local pos = (ges and ges.pos) or (_arg and _arg.pos)
            if pos and card_rect:contains(pos) then
                return true
            end
            closeDialog()
            return true
        end
        dialog = DialogClass:new{}
        self._shelf_manage_dialog = dialog
        UIManager:show(dialog)
        Repaint.setDirty(dialog, "full")
    end
    function api.serverAddressParts(self)
        local host, port, path = split_address(SHARED.services.settings_log.getSetting(self, "address", ""))
        if path ~= "" then host = host .. "/" .. path end
        return host, port
    end
    function api.applyServerAddress(self, ip, port)
        local raw = tostring(ip or "")
        local scheme = raw:match("^(%a[%w+.-]*)://")
        if not scheme then
            scheme = tostring(SHARED.services.settings_log.getSetting(self, "address", "") or ""):match("^(%a[%w+.-]*)://")
        end
        scheme = (scheme and scheme:lower() == "https") and "https" or "http"
        local host, own_port, path = split_address(raw)
        local p = tostring(port or ""):gsub("%s", "")
        if own_port ~= "" then p = own_port end        -- 链接自带端口优先于端口框
        if host == "" then
            SHARED.services.feedback.showInfo(self, {
                msg = _("后端地址是空的"),
                note = _("填后端所在机器的 IP 或域名，例如 192.168.31.65"),
            })
            return false
        end
        if host == "127.0.0.0" then
            SHARED.services.feedback.showInfo(self, {
                msg = _("127.0.0.0 不是可连接的主机"),
                note = _("连本机请填 127.0.0.1；连局域网服务器请填它的实际 IP，例如 192.168.31.65"),
            })
            return false
        end
        if not tostring(host):match("^[%w%.%-%_%[%]:]+$") then
            SHARED.services.feedback.showInfo(self, {
                msg = T(_("主机名「%1」不像 IP 或域名"), tostring(host)),
                note = _("只填 IP 或域名，不要带 http://、端口和路径（端口有单独一格）"),
            })
            return false
        end
        local pnum = tonumber(p)
        if p ~= "" and (not pnum or pnum < 1 or pnum > 65535) then
            SHARED.services.feedback.showInfo(self, {
                msg = T(_("端口「%1」不合法"), tostring(p)),
                note = _("端口需要是 1-65535 之间的数字"),
            })
            return false
        end
        local addr = scheme .. "://" .. host
        if p ~= "" then addr = addr .. ":" .. p end
        if path ~= "" then addr = addr .. "/" .. path end
        local old_addr = tostring(SHARED.services.settings_log.getSetting(self, "address", "") or "")
        SHARED.services.settings_log.saveSetting(self, "address", addr)
        if self._settings_draft then self._settings_draft.address = addr end
        local cur = tostring(self.client.address or ""):gsub("#.*$", ""):gsub("/+$", "")
        local changed = addr ~= cur or addr ~= old_addr
        if changed then
            if self.cover_cache then self.cover_cache.base_url = addr end
            local username = tostring(SHARED.services.settings_log.getSetting(self, "username", "") or "")
            local password = tostring(SHARED.services.settings_log.getSetting(self, "password", "") or "")
            -- 换地址按换账号同一事务处理：取消旧登录、递增代次、登录成功后再清旧书架并拉新书架。
            SHARED.services.backend._syncCredentials(self, username, password, old_addr, true)
            return true
        end
        SHARED.services.backend.clearBackendDown(self)
        SHARED.services.backend.refreshConnStatus(self, "server_save", function(ok, reason)
            if ok then
                SHARED.services.feedback.showInfo(self, {
                    msg = T(_("地址已保存：%1"), display_address(addr)),
                    note = _("连接正常"),
                })
            else
                SHARED.services.feedback.showInfo(self, {
                    msg = T(_("地址已保存：%1"), display_address(addr)),
                    note = T(_("但连接失败：%1\n\n请核对 IP、端口，以及后端服务是否已启动。"),
                        readable_error(reason)),
                })
            end
        end)
        return true
    end
    SHARED.services.server = api
end
return M
