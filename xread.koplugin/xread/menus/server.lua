-- xread.koplugin/xread/menus/server.lua
local Safe = require("xread.core.err").scope("server")
local UIManager = require("ui/uimanager")
local Menu = require("ui/widget/menu")
local Trapper = require("ui/trapper")
local Device = require("device")
local Screen = require("device").screen
local util = require("util")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template
local MessageBox = require("xread.ui.message_box")
local Repaint = require("xread.xreadui.repaint")
local M = {}
-- 0.7.13：把用户可能整条粘贴的地址拆成 host / port / path 三段。
-- 地址栏以前只按 "ip:port" 解析：粘贴 http://192.168.31.65:7777/#/ 会拼成
-- http://http://192.168.31.65:7777/#/:7777，保存后所有接口都失败；回显也还原不回去。
-- 归一化规则：#/ 是前端路由不是接口根，去掉；scheme 由调用方单独取；
-- 空端口返回 ""（不猜 80/443，避免把 http 的 80 写成 :443）。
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
    local host, port = tostring(hostport or ""):match("^([^:]+):(%d+)$")
    if not host then
        host = tostring(hostport or ""):match("^([^:]+)$") or ""
        port = ""
    end
    return host, tostring(port or ""), path
end
M.split_address = split_address
function M.setup(env)
    local XRead = env.XRead
    local readable_error = env.readable_error
    local display_address = env.display_address
    local PAGE_MODES = env.PAGE_MODES
    function XRead:showPageManage()
        -- 4 种翻页分区方案：点条目即选中并生效（阅读中即时重注册分区）
        local cur = self:currentPageMode()
        local items = {}
        for key, mode in pairs(PAGE_MODES) do
            items[#items + 1] = {
                key = key,
                label = mode.label,
                desc = mode.desc,
                selected = key == cur,
            }
        end
        -- 稳定排序：默认方案在前，其余按字母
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
                    self:saveSetting("page_mode", it.key)
                    Safe.safe(function() self:setupCenterTap() end)   -- 阅读中即时生效
                end,
            }
        end
        self:showMoreListPanel(_("翻页管理"), rows, {
            hint = _("四种翻页分区方案，点条目选择；中间一排即呼出阅读工具栏。选中后立即生效。"),
        })
    end
    function XRead:showServerManage()
        -- 0.6.230：卡片骨架在 xread.ui.form_panel，这里只声明地址两个字段
        local FormPanel = require("xread.ui.form_panel")
        local draft = self._server_draft
        if not draft then
            -- 与设置页共用同一份地址解析，避免两处规则不一致
            local ip, port = self:serverAddressParts()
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
                T(_("当前地址：%1"), tostring(self:getSetting("address", "") or "")),
                _("点右上角 ✕ 或弹窗外区域关闭并保存。"),
            },
            reopen = function() self:showServerManage() end,
            on_save = function(d)
                -- 真正的写入/探活逻辑在 applyServerAddress（设置页的地址/端口也用它）
                self:applyServerAddress(d.ip, d.port)
                self._server_draft = nil
            end,
            on_after_close = function()
                self._server_draft = nil
                -- 0.7.14：页面关掉时把「已连接/已断开/连接中」再推一次顶栏。
                -- 探活结论常在页面还开着时就回来了，弹层压着首页，回到首页未必重绘头部；
                -- 这里补推当前状态，且顶栏还没确认连通时真探一次——不等下一拍心跳。
                self:flushConnStatus("server_page")
            end,
        }
    end
    function XRead:showShelfManage()
        -- 0.7.19：原来不探活直接在 UI 线程同步 getBookshelf（无网时冻 12s 超时后误报「书架为空」）。
        -- 改成与首页/书架同一套：先 2.5s 探活，通过后再走后台协程。
        self:withBackend(function()
            self:runQuiet(function()
                if not self:ensureLogin() then return end
                local ok, books, books_err = Safe.safe(function() return self.client:getBookshelf() end)
                if not ok or type(books) ~= "table" then
                    local why = readable_error(tostring(books_err or books or ""))
                    self:showInfo{ title = _("获取书架失败"), msg = why }
                    return
                end
                if #books == 0 then
                    self:showInfo(_("书架为空"))
                    return
                end
                self:_showShelfManageDialog(books, {}, 1)
            end)
        end)
    end
    function XRead:_showShelfManageDialog(books, selected, page)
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
        local face_title = Font:getFace("cfont", 22)
        local face_row = Font:getFace("cfont", 17)
        local face_hint = Font:getFace("smallinfofont", 13)
        local row_h = Screen:scaleBySize(46)
        local btn_h = Screen:scaleBySize(44)
        local rows_per_page = 12
        local page_count = math.max(1, math.ceil(#books / rows_per_page))
        if page < 1 then page = 1 end
        if page > page_count then page = page_count end
        local dialog  -- forward
        local function refresh(new_page)
            if dialog then Repaint.close(dialog) end
            self:_showShelfManageDialog(books, selected, new_page or page)
        end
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
            self.dimen = Geom:new{ w = self.width, h = self.height }
            self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = self.dimen } } }
        end
        function BookRow:onTap()
            if self.callback then self.callback() end
            return true
        end
        local first = (page - 1) * rows_per_page + 1
        local last = math.min(#books, first + rows_per_page - 1)
        local rows = VerticalGroup:new{ align = "left" }
        for i = first, last do
            local book = books[i]
            local url = tostring(book.bookUrl or book.name or i)
            rows[#rows + 1] = BookRow:new{
                text = (book.name or "?") .. "　" .. (book.author or ""),
                checked = selected[url] == true,
                width = inner_w, height = row_h,
                callback = function()
                    selected[url] = not selected[url]
                    refresh()
                end,
            }
        end
        local sel_count = 0
        for _ in pairs(selected) do sel_count = sel_count + 1 end
        local function doDelete()
            local urls = {}
            local by_url = {}
            for i, book in ipairs(books) do
                local url = tostring(book.bookUrl or book.name or i)
                by_url[url] = book
                if selected[url] then urls[#urls + 1] = url end
            end
            if #urls == 0 then self:showInfo(_("先勾选要删除的书")); return end
            MessageBox.confirm{
                title = _("删除书籍"),
                msg = T(_("删除所选 %1 本书？"), #urls),
                note = _("服务器上的书、缓存和进度都会移除，无法撤销。"),
                ok_text = _("删除"),
                callback = function(ok)
                    if not ok then return end
                    Trapper:wrap(function()
                        local ok_n, fail_n = 0, 0
                        local batch_del = {}
                        for _ui, url in ipairs(urls) do batch_del[#batch_del + 1] = by_url[url] end
                        if #batch_del == 1 then
                            local okd = Safe.safe(function() self.client:deleteBook(batch_del[1]) end)
                            if okd then ok_n = 1 else fail_n = 1 end
                        else
                            local okd, deleted = Safe.safe(function() return self.client:deleteBooks(batch_del) end)
                            if okd then
                                ok_n = tonumber(deleted) or #batch_del
                                fail_n = math.max(0, #batch_del - ok_n)
                            else
                                fail_n = #batch_del
                            end
                        end
                        Trapper:clear()
                        if fail_n > 0 then self:showInfo(T(_("删除失败 %1 本"), fail_n)) end
                        -- 本地书架缓存同步清掉：否则退回首页还是旧列表（删了还在）
                        -- 「刚读的书在最前」的排序（被删的书后端不再返回，merge 会自然剔除）。
                        local local_before = nil
                        Safe.safe(function() local_before = self.meta_cache:getShelf(nil) end)
                        Safe.safe(function() self.meta_cache:clearShelf() end)
                        Safe.safe(function()
                            local ok_f, fresh = Safe.safe(function() return self.client:getBookshelf() end)
                            if ok_f and type(fresh) == "table" and #fresh > 0 then
                                fresh = self.meta_cache:mergeShelf(fresh, local_before) or fresh
                                self.meta_cache:putShelf(fresh)
                            end
                        end)
                        self._home_refresh_at = 0
                        -- 重开时重新拉书架
                        self:showShelfManage()
                    end)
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
            if #targets == 0 then self:showInfo(_("先勾选要移动的书")); return end
            -- 0.7.19：先探活再拉分组，避免无网时在 UI 线程同步等超时（同 showShelfManage）
            self:withBackend(function()
                self:runQuiet(function()
                    if not self:ensureLogin() then return end
                    local okg, groups, groups_err = Safe.safe(function() return self.client:getBookGroups() end)
                    if not okg or type(groups) ~= "table" then
                        local why = readable_error(tostring(groups_err or groups or ""))
                        self:showInfo{ title = _("获取分组失败"), msg = why }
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
                            Trapper:wrap(function()
                                local ok_n, fail_n = 0, 0
                                local batch = {}
                                for _ti, b in ipairs(targets) do
                                    local nb = util.tableDeepCopy(b) or b
                                    nb.group = gid
                                    batch[#batch + 1] = nb
                                end
                                local okm = Safe.safe(function() self.client:batchBooks(batch, "upsert") end)
                                if okm then ok_n = #batch else fail_n = #batch end
                                Trapper:clear()
                                if fail_n > 0 then self:showInfo(T(_("移动失败 %1 本"), fail_n)) end
                            end)
                        end
                    end
                    UIManager:show(Menu:new{
                        title = T(_("移动 %1 本到分组"), #targets),
                        item_table = items,
                        width = Screen:getWidth(),
                        height = Screen:getHeight(),
                    })
                end)
            end)
        end
        -- 底部按钮行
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
        local prev_btn = Button:new{
            text = _("上一页"), width = Screen:scaleBySize(120), height = btn_h,
            text_font_size = 15, bordersize = 1, radius = 6,
            enabled = page > 1,
            callback = function() refresh(page - 1) end,
        }
        local next_btn = Button:new{
            text = _("下一页"), width = Screen:scaleBySize(120), height = btn_h,
            text_font_size = 15, bordersize = 1, radius = 6,
            enabled = page < page_count,
            callback = function() refresh(page + 1) end,
        }
        local page_label = TextWidget:new{
            text = tostring(page) .. " / " .. tostring(page_count),
            face = face_row, fgcolor = Blitbuffer.COLOR_BLACK,
        }
        local back_btn = Button:new{
            text = _("返回"), width = Screen:scaleBySize(100), height = btn_h,
            text_font_size = 15, bordersize = 1, radius = 6,
            callback = function()
                -- 兜底成整屏 partial，卡片细边框以灰影留在正文上。必须给 full。
                if dialog then Repaint.close(dialog) end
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
                TextBoxWidget:new{
                    text = T(_("已选 %1 本 · 第 %2 / %3 页"), sel_count, page, page_count)
                        .. _("　点条目勾选/取消；点卡片外或「返回」关闭"),
                    face = face_hint, width = inner_w, fgcolor = Blitbuffer.COLOR_GRAY,
                },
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
        -- 0.7.92：卡片外区域才关闭，卡片内空白/子控件不关闭；触控-only 设备也必须能点卡片外关闭。
        local fsize = frame:getSize()
        local fw = math.min(sw, (fsize and tonumber(fsize.w)) or W)
        local fh = math.min(sh, (fsize and tonumber(fsize.h)) or sh)
        local card_rect = Geom:new{
            x = math.max(0, math.floor((sw - fw) / 2)),
            y = math.max(0, math.floor((sh - fh) / 2)),
            w = fw, h = fh,
        }
        -- 必须用实例（:new）入窗：直接 show 类不会跑 _init，手势广播会 ipairs(nil) 崩溃
        local DialogClass = InputContainer:extend{}
        function DialogClass:init()
            self.dimen = Geom:new{ w = sw, h = sh }
            if Device:hasKeys() then
                self.key_events = { Close = { { Device.input.group.Back } } }
            end
            -- 0.7.93：直接处理 Gesture，避免 Tap 广播误触书行 onTap。
            self.ges_events = {}
            self[1] = CenterContainer:new{ dimen = Geom:new{ w = sw, h = sh }, frame }
        end
        function DialogClass:onClose()
            Repaint.close(self)   -- 0.6.132：close 自带 full
            return true
        end
        function DialogClass:onGesture(ges)
            if ges and ges.ges == "tap" then
                return self:onTap(nil, ges)
            end
            return false
        end
        -- 子控件（书行/按钮）按自身范围先消费；未命中时卡片内吞掉、卡片外关闭
        function DialogClass:onTap(_arg, ges)
            local pos = (ges and ges.pos) or (_arg and _arg.pos)
            if pos and card_rect:contains(pos) then
                return true
            end
            Repaint.close(self)   -- 0.6.132：close 自带 full
            return true
        end
        dialog = DialogClass:new{}
        UIManager:show(dialog)
        -- 任务统一静默执行（不再有进度框），show 之后整体重绘一次，避免残影
        Repaint.setDirty(dialog, "full")
    end
    function XRead:serverAddressParts()
        local host, port, path = split_address(self:getSetting("address", ""))
        -- 只有带路径时才把 path 拼回 ip 框，避免常见形态显示成 "192.168.31.65/…"
        if path ~= "" then host = host .. "/" .. path end
        return host, port
    end
    function XRead:applyServerAddress(ip, port)
        -- 0.7.13：ip 入参可能是「192.168.31.65」，也可能是整条链接
        -- （http://192.168.31.65:7777/#/）。统一拆开再校验，绝不直接拼字符串。
        local raw = tostring(ip or "")
        local scheme = raw:match("^(%a[%w+.-]*)://")
        -- 只改端口时 raw 里没有 scheme：沿用当前设置，别把 https 降级成 http
        if not scheme then
            scheme = tostring(self:getSetting("address", "") or ""):match("^(%a[%w+.-]*)://")
        end
        scheme = (scheme and scheme:lower() == "https") and "https" or "http"
        local host, own_port, path = split_address(raw)
        local p = tostring(port or ""):gsub("%s", "")
        if own_port ~= "" then p = own_port end        -- 链接自带端口优先于端口框
        if host == "" then
            self:showInfo{
                msg = _("后端地址是空的"),
                note = _("填后端所在机器的 IP 或域名，例如 192.168.31.65"),
            }
            return false
        end
        -- 真机事故：地址被填成 127.0.0.0（本机地址应为 127.0.0.1）。它不是可连接的主机，
        -- 探活永远失败，后台每次预取都刷一遍错误栈——这里直接拦下并说清正确写法。
        if host == "127.0.0.0" then
            self:showInfo{
                msg = _("127.0.0.0 不是可连接的主机"),
                note = _("连本机请填 127.0.0.1；连局域网服务器请填它的实际 IP，例如 192.168.31.65"),
            }
            return false
        end
        if not tostring(host):match("^[%w%.%-%_%[%]:]+$") then
            self:showInfo{
                msg = T(_("主机名「%1」不像 IP 或域名"), tostring(host)),
                note = _("只填 IP 或域名，不要带 http://、端口和路径（端口有单独一格）"),
            }
            return false
        end
        local pnum = tonumber(p)
        if p ~= "" and (not pnum or pnum < 1 or pnum > 65535) then
            self:showInfo{
                msg = T(_("端口「%1」不合法"), tostring(p)),
                note = _("端口需要是 1-65535 之间的数字"),
            }
            return false
        end
        local addr = scheme .. "://" .. host
        if p ~= "" then addr = addr .. ":" .. p end
        if path ~= "" then addr = addr .. "/" .. path end
        self:saveSetting("address", addr)
        -- 比较前把旧值也归一化（尾斜杠/# 残留不算「改过」，免得白白清一次登录态）
        local cur = tostring(self.client.address or ""):gsub("#.*$", ""):gsub("/+$", "")
        local changed = addr ~= cur
        if changed then
            self.client.address = addr
            self.client.accessToken = nil   -- 换地址后需重登
            Safe.safe(function() self:_clearAuthState() end)
            if self.cover_cache then self.cover_cache.base_url = addr end
        end
        -- 地址改动后：立刻解除「连不上」冷却，并异步测一次新地址
        -- （以前要等到下一次点开页面才发现地址还是错的，且没有任何回执）
        self:clearBackendDown()
        if changed then
            -- 0.7.14：地址一改，顶部立刻回到「连接中」，结论出来再写「已连接/已断开」。
            -- 统一走 refreshConnStatus（同一时刻只认最后一次探活），回执仍在这里弹卡。
            self:refreshConnStatus("server_save", function(ok, reason)
                if ok then
                    self:showInfo{
                        msg = T(_("地址已保存：%1"), display_address(addr)),
                        note = _("连接正常"),
                    }
                else
                    self:showInfo{
                        msg = T(_("地址已保存：%1"), display_address(addr)),
                        note = T(_("但连接失败：%1\n\n请核对 IP、端口，以及后端服务是否已启动。"),
                            readable_error(reason)),
                    }
                end
            end)
        end
        return true
    end
end
return M
