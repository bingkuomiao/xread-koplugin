-- xread.koplugin/xread/menus/settings.lua

local Safe = require("xread.core.err").scope("settings")
local UIManager = require("ui/uimanager")
local Screen = require("device").screen
local util = require("util")
local logger = require("logger")
local _ = require("gettext")
local AutoSleep = require("xread.core.autosleep")
local Repaint = require("xread.xreadui.repaint")
local MenuBuilder = require("xread.ui.menu_builder")
local MU = require("xread.xreadui.util")

local M = {}

function M.setup(env)
    local XRead = env.XRead
    local PAGE_MODES = env.PAGE_MODES

    function XRead:showSettings()
        -- 首页齿轮「设置」：地址管理 / 账号管理 / 翻页管理。
        -- 版式用「分组卡片」：每组一个圆角白框、组内行之间一条细线、组与组之间留白。
        -- 原来所有行挤成一竖列，分组标题和下一行贴在一起，看着很挤。
        local VerticalGroup = require("ui/widget/verticalgroup")
        local VerticalSpan = require("ui/widget/verticalspan")
        local TextWidget = require("ui/widget/textwidget")
        local Font = require("ui/font")
        local Blitbuffer = require("ffi/blitbuffer")
        -- 草稿：账号 / 缓存项跨面板重建保留（点地址、点账号都会重建面板）
        local draft = self._settings_draft
        if not draft then
            local depth = tostring(self:getSetting("cache_depth", "50") or "50")
            -- "none" = 50/100/全部 都不选（不缓存），必须原样保留；
            -- 其它未知值才回落到默认 50。
            if depth ~= "all" and depth ~= "100" and depth ~= "none" then depth = "50" end
            draft = {
                username = tostring(self:getSetting("username", "") or ""),
                password = tostring(self:getSetting("password", "") or ""),
                nickname = tostring(self:getSetting("nickname", "") or ""),
                max_chapters = tonumber(self:getSetting("max_chapters", "3")) or 3,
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
        local face_title = Font:getFace("cfont", 22)
        local face_group = Font:getFace("cfont", 15)
        local face_row = Font:getFace("cfont", 17)
        local face_value = Font:getFace("cfont", 16)
        local face_hint = Font:getFace("smallinfofont", 13)
        local face_desc = Font:getFace("cfont", 13)
        local dialog  -- forward

        local function saveDraft()
            local old_username = self:getSetting("username", "")
            local old_password = self:getSetting("password", "")
            local old_address = self:getSetting("address", "")
            self:saveSetting("nickname", draft.nickname)
            self:saveSetting("username", draft.username)
            self:saveSetting("password", draft.password)
            -- 账号/密码变更：清旧 token、按新账号重登（延迟到面板关掉之后）
            self:_syncCredentials(old_username, old_password, old_address, true)
        end

        local function closeSelf()
            Repaint.close(dialog)   -- 0.6.132：close 自带 full
        end

        local function saveAndClose()
            saveDraft()
            self._settings_draft = nil
            closeSelf()
            self:_refreshHomeIfOpen()   -- 昵称改动实时反映到首页
            -- 0.7.14：设置页里改过地址/端口/账号的话，关页时把连接状态补推一次顶栏，
            -- 不让首页顶部挂着旧地址时期的「已断开」，也不必等下一拍心跳。
            self:flushConnStatus("settings_page")
        end

        local function refreshDialog()
            -- 0.7.70：替换式重开走大面板清底刷新（e-ink 用 no-merge partial，避免旧正文透出）
            if dialog then Repaint.close(dialog) end
            Repaint.setDirty("all", Repaint.panel_mode())
            self:showSettings()
        end

        -- ---------- 版式零件 ----------
        -- ---------- 版式零件（与书内设置、缓存管理共用 menu_builder） ----------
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

        -- 0.6.230：输入弹窗收到 xread.ui.form_panel（与账号/地址卡同一份实现）
        local FormPanel = require("xread.ui.form_panel")
        local function editText(title, initial, is_password, on_ok, extra)
            extra = type(extra) == "table" and extra or {}
            FormPanel.editField{
                title = title, value = initial,
                password = is_password, on_ok = on_ok,
                validate = extra.validate,
                invalid_text = extra.invalid_text,
            }
        end

        -- ---------- 地址管理 ----------
        local ip, port = self:serverAddressParts()
        local address_row = row(_("地址"), ip ~= "" and ip or _("(未设置)"), function()
            editText(_("地址"), ip, false, function(value)
                self:applyServerAddress(value, port)
                refreshDialog()
            end)
        end, { arrow = true })
        local port_row = row(_("端口"), port ~= "" and port or _("(未设置)"), function()
            editText(_("端口"), port, false, function(value)
                self:applyServerAddress(ip, value)
                refreshDialog()
            end)
        end, { arrow = true })

        -- ---------- 账号管理 ----------
        local nickname_row = row(_("昵称"), draft.nickname ~= "" and draft.nickname or _("(未设置)"), function()
            editText(_("昵称"), draft.nickname, false, function(value)
                draft.nickname = tostring(value or "")
                refreshDialog()
            end, { validate = MU.nickname_width_ok, invalid_text = MU.nickname_limit_text() })
        end, { arrow = true })
        local username_row = row(_("账号"), draft.username ~= "" and draft.username or _("(未设置)"), function()
            editText(_("账号"), draft.username, false, function(value)
                draft.username = tostring(value or "")
                refreshDialog()
            end)
        end, { arrow = true })
        local password_row = row(_("密码"), draft.password ~= "" and "******" or _("(未设置)"), function()
            editText(_("密码"), draft.password, true, function(value)
                draft.password = tostring(value or "")
                refreshDialog()
            end)
        end, { arrow = true })

        -- ---------- 翻页管理 ----------
        -- 四种方案（上下 / 左右 / 左上 / 右上）；选中即生效（阅读中会重新注册分区）
        local PAGE_MODE_TEXT = {
            default = { label = _("上下分区"), desc = _("上点上一页 · 下点下一页") },
            left_right = { label = _("左右分区"), desc = _("左点上一页 · 右点下一页") },
            top_left = { label = _("左上分区"), desc = _("左上点上一页 · 其余点下一页") },
            top_right = { label = _("右上分区"), desc = _("右上点上一页 · 其余点下一页") },
        }
        local cur_mode = self:currentPageMode()
        local page_keys = {}
        for key in pairs(PAGE_MODES) do page_keys[#page_keys + 1] = key end
        table.sort(page_keys, function(a, b)
            if (a == "default") ~= (b == "default") then return a == "default" end
            return tostring(a) < tostring(b)
        end)
        local page_rows = {}
        for _i, key in ipairs(page_keys) do
            local info = PAGE_MODE_TEXT[key] or {}
            local chosen = key == cur_mode
            local mode_key = key
            page_rows[#page_rows + 1] = row(
                (chosen and "● " or "○ ") .. tostring(info.label or key),
                tostring(info.desc or ""),
                function()
                    self:saveSetting("page_mode", mode_key)
                    Safe.safe(function() self:setupCenterTap() end)   -- 阅读中即时生效
                    refreshDialog()
                end,
                { value_face = face_desc, selected = chosen })
        end


        -- ---------- 休眠管理（0.7.88） ----------
        local IDLE_OPTIONS = { 0, 5, 10, 15, 30 }
        local function idle_text(minutes)
            if minutes <= 0 then return _("关闭") end
            return string.format(_("%d 分钟"), minutes)
        end
        local cur_idle = AutoSleep.get_idle_minutes(self)
        local idle_row = row(_("自动休眠"), idle_text(cur_idle), function()
            local idx
            for i, v in ipairs(IDLE_OPTIONS) do
                if v == cur_idle then idx = i; break end
            end
            local next_idle
            if idx then
                next_idle = IDLE_OPTIONS[(idx % #IDLE_OPTIONS) + 1]
            else
                next_idle = IDLE_OPTIONS[1]
                for _, v in ipairs(IDLE_OPTIONS) do
                    if v > cur_idle then next_idle = v; break end
                end
            end
            AutoSleep.set_idle_minutes(self, next_idle)
            refreshDialog()
        end, { arrow = true })
        local cover_supported = AutoSleep.cover_supported()
        local cover_on = AutoSleep.cover_enabled()
        local cover_row = row(_("合盖休眠"),
            cover_supported and (cover_on and _("开启") or _("关闭")) or _("本机不支持"),
            function()
                if not cover_supported then return end
                AutoSleep.set_cover_enabled(self, not cover_on)
                refreshDialog()
            end,
            { arrow = cover_supported })

        -- 内连划两次」，不再提供「只认边缘滑动 / 关闭滑动」的可选项，设置页也不显示。
        local rows = VerticalGroup:new{ align = "left" }
        rows[#rows + 1] = groupTitle(_("地址管理"))
        rows[#rows + 1] = card({ address_row, port_row })
        rows[#rows + 1] = groupTitle(_("账号管理"))
        rows[#rows + 1] = card({ nickname_row, username_row, password_row })
        rows[#rows + 1] = groupTitle(_("翻页管理"))
        rows[#rows + 1] = card(page_rows)
        rows[#rows + 1] = groupTitle(_("休眠管理"))
        rows[#rows + 1] = card({ idle_row, cover_row })
        rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(14) }
        rows[#rows + 1] = TextWidget:new{
            text = _("点空白处或按返回键关闭并保存；地址/端口立即生效。"),
            face = face_hint, fgcolor = Blitbuffer.COLOR_GRAY_6,
            max_width = inner_w,
        }
        rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(3) }
        dialog = MenuBuilder.show_panel{
            title = _("设置"), rows = rows, inner_w = inner_w, pad = pad, sh = sh,
            face_title = face_title, on_close = saveAndClose,
            title_extra = pad, hide_h_scrollbar = true,
        }
    end

end

return M
