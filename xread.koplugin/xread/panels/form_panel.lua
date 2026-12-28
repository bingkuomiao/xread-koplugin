-- xread.koplugin/xread/panels/form_panel.lua
local UIManager = require("ui/uimanager")
local InputDialog = require("ui/widget/inputdialog")
local Screen = require("device").screen
local _ = require("gettext")
local Font = require("ui/font")
local Blitbuffer = require("ffi/blitbuffer")
local Geom = require("ui/geometry")
local VerticalGroup = require("ui/widget/verticalgroup")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local FrameContainer = require("ui/widget/container/framecontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local MessageBox = require("xread.panels.message_box")
local InputContainer = require("ui/widget/container/inputcontainer")
local TextWidget = require("ui/widget/textwidget")
local TextBoxWidget = require("ui/widget/textboxwidget")
local LineWidget = require("ui/widget/linewidget")
local GestureRange = require("ui/gesturerange")
local UICommon = require("xread.uikit.ui_common")
local Repaint = require("xread.uikit.repaint")
local M = {}
function M.metrics(max_w)
    local sw = Screen:getWidth()
    local W = math.min(sw - 80, max_w or 700)
    local pad = math.floor(sw * 0.03)
    return {
        W = W,
        pad = pad,
        inner_w = W - pad * 2,
        face_title = Font:getFace("cfont", 24),
        face_row = Font:getFace("cfont", 19),
        face_hint = Font:getFace("smallinfofont", 14),
        row_h = Screen:scaleBySize(52),
        gap = Screen:scaleBySize(12),
        section_gap = Screen:scaleBySize(14),
    }
end
local function makeFieldRow(face_row)
    local FieldRow = InputContainer:extend{
        label = nil, value = nil, width = nil, height = nil, callback = nil,
    }
    function FieldRow:init()
        local hpad = Screen:scaleBySize(14)
        local lw = Screen:scaleBySize(110)
        local label_w = TextWidget:new{
            text = self.label, face = face_row, bold = true,
            fgcolor = Blitbuffer.COLOR_BLACK,
            max_width = lw,
        }
        local value_w = TextWidget:new{
            text = self.value, face = face_row,
            fgcolor = Blitbuffer.COLOR_BLACK,
            max_width = self.width - hpad * 2 - lw,
        }
        self.frame = FrameContainer:new{
            bordersize = 1, color = Blitbuffer.COLOR_GRAY_D,
            background = Blitbuffer.COLOR_WHITE,
            padding = 0, margin = 0,
            padding_left = hpad, padding_right = hpad,
            width = self.width, height = self.height,
            LeftContainer:new{
                dimen = Geom:new{ w = self.width - 2 * hpad, h = self.height },
                HorizontalGroup:new{
                    align = "center", label_w,
                    HorizontalSpan:new{ width = Screen:scaleBySize(10) },
                    value_w,
                },
            },
        }
        self[1] = self.frame
        self.value_widget = value_w
        self.dimen = Geom:new{ w = self.width, h = self.height }
        self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = self.dimen } } }
    end
    function FieldRow:onTap()
        if self.callback then self.callback() end
        return true
    end
    function FieldRow:setValue(value)
        self.value = value
        if self.value_widget then self.value_widget:setText(tostring(value or "")) end
    end
    return FieldRow
end
function M.editField(opts)
    local d
    d = InputDialog:new{
        title = opts.title,
        input = tostring(opts.value or ""),
        input_type = opts.password and "password" or "string",
        text = opts.password and _("密码将以明文保存在本地配置文件中") or nil,
        buttons = {{
            { text = _("取消"), callback = function() Repaint.close(d) end },
            {
                text = _("确定"), is_enter_default = true,
                callback = function()
                    local v = d:getInputValue()
                    if opts.validate and not opts.validate(v) then
                        if MessageBox and MessageBox.toast then
                            MessageBox.toast(opts.invalid_text or _("输入不合法"))
                        end
                        return
                    end
                    Repaint.close(d)
                    if opts.on_ok then opts.on_ok(v) end
                end,
            },
        }},
    }
    UIManager:show(d)
    d:onShowKeyboard()
    return d
end
function M.show(opts)
    local draft = opts.draft
    local initial = rawget(draft, "_form_initial")
    if not initial then
        initial = {}
        for _, f in ipairs(opts.fields or {}) do initial[f.key] = draft[f.key] end
        rawset(draft, "_form_initial", initial)
    end
    local m = M.metrics(opts.width)
    local FieldRow = makeFieldRow(m.face_row)
    local placeholder = opts.value_placeholder or _("(未设置)")
    local dialog
    local function shownFor(f)
        local raw = draft[f.key]
        if f.format then return f.format(raw, f) end
        local shown = tostring(raw or "")
        if shown == "" then shown = placeholder end
        return shown
    end
    local function draftChanged()
        for _, f in ipairs(opts.fields or {}) do
            if draft[f.key] ~= initial[f.key] then return true end
        end
    end
    local function refreshDialog()
        if dialog then
            Repaint.setDirty(dialog, Repaint.panel_mode())
        elseif opts.reopen then
            Repaint.setDirty("all", Repaint.panel_mode())
            opts.reopen()
        end
    end
    local rows_by_key = {}
    local function editField(field)
        M.editField{
            title = field.label,
            value = draft[field.key],
            password = field.password,
            validate = field.validate,
            invalid_text = field.invalid_text,
            on_ok = function(v)
                draft[field.key] = v
                local row = rows_by_key[field.key]
                if row then
                    row:setValue(shownFor(field))
                    Repaint.setDirty(dialog or "all", Repaint.panel_mode())
                else
                    refreshDialog()
                end
            end,
        }
    end
    local function saveAndClose()
        local changed = draftChanged()
        if changed and opts.on_save and opts.on_save(draft) == false then return false end
        Repaint.close(dialog)   -- 0.6.132：close 自带 full
        if opts.on_after_close then opts.on_after_close(changed) end
    end
    local rows = VerticalGroup:new{ align = "left" }
    for i, f in ipairs(opts.fields) do
        if i > 1 then
            rows[#rows + 1] = HorizontalSpan:new{ width = m.gap }
        end
        local row = FieldRow:new{
            label = f.label, value = shownFor(f),
            width = m.inner_w, height = m.row_h,
            callback = function() editField(f) end,
        }
        rows_by_key[f.key] = row
        rows[#rows + 1] = row
    end
    for _i, hint in ipairs(opts.hints or {}) do
        rows[#rows + 1] = HorizontalSpan:new{ width = m.gap }
        rows[#rows + 1] = TextBoxWidget:new{
            text = hint, face = m.face_hint, width = m.inner_w,
            fgcolor = Blitbuffer.COLOR_GRAY_6,
        }
    end
    local card = VerticalGroup:new{ align = "left" }
    local title_tw = TextWidget:new{
        text = opts.title, face = m.face_title, bold = true,
        fgcolor = Blitbuffer.COLOR_BLACK,
    }
    local close_w = UICommon.closeButtonSize()
    local stretch = m.inner_w - title_tw:getSize().w - close_w
    if stretch < 0 then stretch = 0 end
    card[#card + 1] = HorizontalGroup:new{ align = "center",
        title_tw, HorizontalSpan:new{ width = stretch },
        UICommon.closeButtonAtEdge(saveAndClose, m.pad, close_w) }
    card[#card + 1] = HorizontalSpan:new{ width = m.section_gap }
    card[#card + 1] = LineWidget:new{
        dimen = Geom:new{ w = m.inner_w, h = 1 },
        background = Blitbuffer.COLOR_GRAY_D,
    }
    card[#card + 1] = HorizontalSpan:new{ width = m.section_gap }
    card[#card + 1] = rows
    local Modal = require("xread.uikit.modal")
    dialog = Modal.show{
        frame = FrameContainer:new{
            bordersize = 2, color = Blitbuffer.COLOR_BLACK,
            background = Blitbuffer.COLOR_WHITE, radius = 8,
            padding = m.pad, margin = 0,
            card,
        },
        on_close = saveAndClose,
    }
    dialog.field_count = #opts.fields
    dialog.panel_title = opts.title
    return dialog
end
return M
