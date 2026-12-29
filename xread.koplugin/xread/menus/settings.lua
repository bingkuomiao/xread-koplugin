-- xread.koplugin/xread/menus/settings.lua
local Safe = require("xread.core.err").scope("settings")
local Screen = require("device").screen
local util = require("util")
local logger = require("logger")
local _ = require("gettext")
local Repaint = require("xread.uikit.repaint")
local MenuBuilder = require("xread.panels.menu_builder")
local MU = require("xread.uikit.util")
local M = {}
function M.setup(env)
    local XRead = env.XRead
    local SHARED = env.SHARED
    local PAGE_MODES = env.PAGE_MODES
    local api = SHARED.services.menu_entries or {}; SHARED.services.menu_entries = api
    function api.showSettings(self)
        local VerticalGroup = require("ui/widget/verticalgroup")
        local VerticalSpan = require("ui/widget/verticalspan")
        local TextWidget = require("ui/widget/textwidget")
        local Font = require("ui/font")
        local Blitbuffer = require("ffi/blitbuffer")
        local draft = self._settings_draft
        if not draft then
            local depth = tostring(SHARED.services.settings_log.getSetting(self, "cache_depth", "50") or "50")
            if depth ~= "all" and depth ~= "100" and depth ~= "none" then depth = "50" end
            draft = {
                username = tostring(SHARED.services.settings_log.getSetting(self, "username", "") or ""),
                password = tostring(SHARED.services.settings_log.getSetting(self, "password", "") or ""),
                nickname = tostring(SHARED.services.settings_log.getSetting(self, "nickname", "") or ""),
                address = tostring(SHARED.services.settings_log.getSetting(self, "address", "") or ""),
                max_chapters = tonumber(SHARED.services.settings_log.getSetting(self, "max_chapters", "3")) or 3,
                cache_depth = depth,
            }
            self._settings_draft = draft
        end
        local sw, sh = Screen:getWidth(), Screen:getHeight()
        local W = math.min(sw - Screen:scaleBySize(56), Screen:scaleBySize(880))
        local pad = Screen:scaleBySize(18)
        local inner_w = W - pad * 2
        local hpad = Screen:scaleBySize(16)          -- 行内左右留白
        local content_w = inner_w - 2 * hpad
        local row_h = math.max(Screen:scaleBySize(44),
            math.min(Screen:scaleBySize(58), math.floor(sh * 0.05)))
        local face_title = Font:getFace("cfont", 24)
        local face_group = Font:getFace("cfont", 17)
        local face_row = Font:getFace("cfont", 19)
        local face_value = Font:getFace("cfont", 18)
        local face_hint = Font:getFace("smallinfofont", 14)
        local face_desc = Font:getFace("cfont", 15)
        local dialog  -- forward
        local function saveDraft()
            local old_username = SHARED.services.settings_log.getSetting(self, "username", "")
            local old_password = SHARED.services.settings_log.getSetting(self, "password", "")
            -- 地址修改在 applyServerAddress 中即时保存并已更新 draft.address，避免关闭时重复切号。
            local old_address = draft.address or SHARED.services.settings_log.getSetting(self, "address", "")
            SHARED.services.settings_log.saveSetting(self, "nickname", draft.nickname)
            SHARED.services.settings_log.saveSetting(self, "username", draft.username)
            SHARED.services.settings_log.saveSetting(self, "password", draft.password)
            SHARED.services.backend._syncCredentials(self, old_username, old_password, old_address, true)
        end
        local function closeSelf()
            Repaint.close(dialog)   -- 0.6.132：close 自带 full
        end
        local function saveAndClose()
            saveDraft()
            self._settings_draft = nil
            closeSelf()
            local refreshed = SHARED.services.home.refreshHomeAccountName
                and SHARED.services.home.refreshHomeAccountName(self)
            if not refreshed then SHARED.services.home.refreshHomeIfOpen(self) end   -- 昵称改动实时反映到首页
            SHARED.services.backend.flushConnStatus(self, "settings_page")
        end
        local function repaintDialog()
            if dialog then Repaint.setDirty(dialog, Repaint.panel_mode()) end
        end
        local MB = MenuBuilder.new{
            inner_w = inner_w, content_w = content_w, hpad = hpad, row_h = row_h,
            label_ratio = 0.50,
            faces = { group = face_group, row = face_row, value = face_value },
            title = { color = Blitbuffer.COLOR_BLACK,
                gap_top = Screen:scaleBySize(16), gap_bottom = Screen:scaleBySize(7) },
            value = { color = Blitbuffer.COLOR_BLACK },
        }
        local groupTitle, card = MB.group_title, MB.card
        local row = MB.row
        local FormPanel = require("xread.panels.form_panel")
        local function editText(title, initial, is_password, on_ok, extra)
            extra = type(extra) == "table" and extra or {}
            FormPanel.editField{
                title = title, value = initial,
                password = is_password, on_ok = on_ok,
                validate = extra.validate,
                invalid_text = extra.invalid_text,
            }
        end
        local ip, port = SHARED.services.server.serverAddressParts(self)
        local address_row, port_row, nickname_row, username_row, password_row
        local function shown_text(v)
            return tostring(v or "") ~= "" and tostring(v) or _("(未设置)")
        end
        address_row = row(_("地址"), shown_text(ip), function()
            editText(_("地址"), ip, false, function(value)
                if not SHARED.services.server.applyServerAddress(self, value, port) then return end
                ip, port = SHARED.services.server.serverAddressParts(self)
                address_row:setValue(shown_text(ip))
                port_row:setValue(shown_text(port))
                repaintDialog()
            end)
        end, { arrow = true })
        port_row = row(_("端口"), shown_text(port), function()
            editText(_("端口"), port, false, function(value)
                if not SHARED.services.server.applyServerAddress(self, ip, value) then return end
                ip, port = SHARED.services.server.serverAddressParts(self)
                address_row:setValue(shown_text(ip))
                port_row:setValue(shown_text(port))
                repaintDialog()
            end)
        end, { arrow = true })
        nickname_row = row(_("昵称"), shown_text(draft.nickname), function()
            editText(_("昵称"), draft.nickname, false, function(value)
                draft.nickname = tostring(value or "")
                nickname_row:setValue(shown_text(draft.nickname))
                repaintDialog()
            end, { validate = MU.nickname_width_ok, invalid_text = MU.nickname_limit_text() })
        end, { arrow = true })
        username_row = row(_("账号"), shown_text(draft.username), function()
            editText(_("账号"), draft.username, false, function(value)
                draft.username = tostring(value or "")
                username_row:setValue(shown_text(draft.username))
                repaintDialog()
            end)
        end, { arrow = true })
        password_row = row(_("密码"), draft.password ~= "" and "******" or _("(未设置)"), function()
            editText(_("密码"), draft.password, true, function(value)
                draft.password = tostring(value or "")
                password_row:setValue(draft.password ~= "" and "******" or _("(未设置)"))
                repaintDialog()
            end)
        end, { arrow = true })
        local PAGE_MODE_TEXT = {
            default = { label = _("上下分区"), desc = _("上点上一页 · 下点下一页") },
            left_right = { label = _("左右分区"), desc = _("左点上一页 · 右点下一页") },
            top_left = { label = _("左上分区"), desc = _("左上点上一页 · 其余点下一页") },
            top_right = { label = _("右上分区"), desc = _("右上点上一页 · 其余点下一页") },
        }
        local cur_mode = SHARED.services.page_mode.currentPageMode(self)
        local page_keys = {}
        for key in pairs(PAGE_MODES) do page_keys[#page_keys + 1] = key end
        table.sort(page_keys, function(a, b)
            if (a == "default") ~= (b == "default") then return a == "default" end
            return tostring(a) < tostring(b)
        end)
        local page_rows = {}
        local page_rows_by_key = {}
        for _i, key in ipairs(page_keys) do
            local info = PAGE_MODE_TEXT[key] or {}
            local chosen = key == cur_mode
            local mode_key = key
            local r
            r = row(
                (chosen and "● " or "○ ") .. tostring(info.label or key),
                tostring(info.desc or ""),
                function()
                    local prev_key = SHARED.services.page_mode.currentPageMode(self)
                    if prev_key == mode_key then return end
                    SHARED.services.settings_log.saveSetting(self, "page_mode", mode_key)
                    Safe.safe(function() SHARED.services.page_mode.setupCenterTap(self) end)   -- 阅读中即时生效
                    for k, rr in pairs(page_rows_by_key) do
                        local hit = k == mode_key
                        local item = PAGE_MODE_TEXT[k] or {}
                        rr:setLabel((hit and "● " or "○ ") .. tostring(item.label or k))
                        rr:setSelected(hit)
                    end
                    local ra = page_rows_by_key[prev_key] and page_rows_by_key[prev_key]._screen_rect
                    local rb = page_rows_by_key[mode_key] and page_rows_by_key[mode_key]._screen_rect
                    if ra and rb then
                        local x, y = math.min(ra.x, rb.x) - 2, math.min(ra.y, rb.y) - 2
                        local x2 = math.max(ra.x + ra.w, rb.x + rb.w) + 2
                        local y2 = math.max(ra.y + ra.h, rb.y + rb.h) + 2
                        Repaint.setDirty(dialog, Repaint.panel_mode(),
                            require("ui/geometry"):new{ x = x, y = y, w = x2 - x, h = y2 - y })
                    else
                        repaintDialog()
                    end
                end,
                { value_face = face_desc, selected = chosen })
            page_rows[#page_rows + 1] = r
            page_rows_by_key[key] = r
        end
        local rows = VerticalGroup:new{ align = "left" }
        rows[#rows + 1] = groupTitle(_("地址管理"))
        rows[#rows + 1] = card({ address_row, port_row })
        rows[#rows + 1] = groupTitle(_("账号管理"))
        rows[#rows + 1] = card({ nickname_row, username_row, password_row })
        rows[#rows + 1] = groupTitle(_("翻页管理"))
        rows[#rows + 1] = card(page_rows)
        rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(14) }
        rows[#rows + 1] = TextWidget:new{
            text = _("点右上角 ✕ 或弹窗外区域关闭并保存；地址/端口立即生效。"),
            face = face_hint, fgcolor = Blitbuffer.COLOR_GRAY_6,
            max_width = inner_w,
        }
        rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(3) }
        dialog = MenuBuilder.show_panel{
            title = _("设置"), rows = rows, inner_w = inner_w, pad = pad, sh = sh,
            face_title = face_title, on_close = saveAndClose,
            hide_h_scrollbar = true,
        }
    end
end
return M
