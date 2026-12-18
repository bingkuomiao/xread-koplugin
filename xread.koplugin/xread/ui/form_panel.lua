-- xread.koplugin/xread/ui/form_panel.lua
-- 0.6.230：字段表单卡片骨架（账号管理 / 地址管理与设置页共用）。
--
-- 背景：`menus/account.lua` 与 `menus/server.lua` 各自复制了一整套同样的东西——
-- 字段行 FieldRow（1px 灰边 + 左标签 + 右取值 + 点击热区）、编辑弹窗 InputDialog、
-- 标题行右侧 ✕、贯通分割线、圆角白底卡片、Modal 外壳。8 行滑窗在两者之间量出
-- 80 个重复窗口，全部来自这段骨架。这里收成一份，两个面板只声明「标题 + 字段 +
-- 保存动作」，几何与配色与复制前逐像素一致。
--
-- 只抽「版式与交互骨架」，不碰业务：draft 存哪里、保存后做什么、刷新时重开哪个
-- 面板，都由调用方传入。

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
local MessageBox = require("xread.ui.message_box")
local InputContainer = require("ui/widget/container/inputcontainer")
local TextWidget = require("ui/widget/textwidget")
local TextBoxWidget = require("ui/widget/textboxwidget")
local LineWidget = require("ui/widget/linewidget")
local GestureRange = require("ui/gesturerange")
local UICommon = require("xread.ui.ui_common")
local Repaint = require("xread.xreadui.repaint")

local M = {}

--- 表单卡片的尺寸与字体：账号页 / 地址页共用同一套（宽度上限 700）。
function M.metrics(max_w)
    local sw = Screen:getWidth()
    local W = math.min(sw - 80, max_w or 700)
    local pad = math.floor(sw * 0.03)
    return {
        W = W,
        pad = pad,
        inner_w = W - pad * 2,
        face_title = Font:getFace("cfont", 22),
        face_row = Font:getFace("cfont", 18),
        face_hint = Font:getFace("smallinfofont", 13),
        row_h = Screen:scaleBySize(52),
        gap = Screen:scaleBySize(12),
        section_gap = Screen:scaleBySize(14),
    }
end

--- 字段行：左标签（黑）+ 右取值（黑），整行可点。
local function makeFieldRow(face_row)
    local FieldRow = InputContainer:extend{
        label = nil, value = nil, width = nil, height = nil, callback = nil,
    }
    function FieldRow:init()
        local hpad = Screen:scaleBySize(14)
        local lw = Screen:scaleBySize(110)
        local label_w = TextWidget:new{
            text = self.label, face = face_row,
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
        self.dimen = Geom:new{ w = self.width, h = self.height }
        self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = self.dimen } } }
    end
    function FieldRow:onTap()
        if self.callback then self.callback() end
        return true
    end
    return FieldRow
end

--- 单字段编辑弹窗：确定后写回 draft 并重开面板（避免整屏黑闪）。
-- opts.validate(v) 返回 false 时不关闭弹窗，只弹提示，让用户继续改。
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
                        -- 0.6.301：超限时不关窗，只弹提示，用户可继续改短再确定。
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

--- 显示字段表单卡片。
-- opts 必填：title、draft、fields、on_save、reopen
--   fields 每项：{ key=, label=, password=bool, format=function(value, field) }
--   reopen：刷新时重开哪个面板（self:showAccountManage 之类）
-- opts 可选：
--   width（默认 700）、hints（字符串数组，逐行灰色小字）、
--   on_after_close（保存并关闭之后做的事）、
--   value_placeholder（默认「(未设置)」）
function M.show(opts)
    local draft = opts.draft
    -- 0.7.61：基线快照必须跟着共享 draft 走，不能每次 show 重拍。
    -- 字段编辑后 refreshDialog() 会用同一份 draft（self._account_draft /
    -- self._server_draft）重开面板；若每次都从「改后的 draft」重拍 initial，
    -- draftChanged() 永远返回 false，on_save 永不触发 —— 地址/账号填了不保存。
    -- 基线只在 draft 首次创建时拍一次，重开复用；调用方关页时会把 draft 置 nil，
    -- 下次打开是全新 draft，自然拿到新基线。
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
    local function draftChanged()
        for _, f in ipairs(opts.fields or {}) do
            if draft[f.key] ~= initial[f.key] then return true end
        end
    end

    local function refreshDialog()
        -- 0.7.70：替换式重开走大面板清底刷新（e-ink 用 no-merge partial，避免旧正文透出）
        if dialog then Repaint.close(dialog) end
        Repaint.setDirty("all", Repaint.panel_mode())
        if opts.reopen then opts.reopen() end
    end

    local function editField(field)
        M.editField{
            title = field.label,
            value = draft[field.key],
            password = field.password,
            validate = field.validate,
            invalid_text = field.invalid_text,
            on_ok = function(v)
                draft[field.key] = v
                refreshDialog()
            end,
        }
    end

    local function saveAndClose()
        local changed = draftChanged()
        if changed and opts.on_save then opts.on_save(draft) end
        Repaint.close(dialog)   -- 0.6.132：close 自带 full
        if opts.on_after_close then opts.on_after_close(changed) end
    end

    local rows = VerticalGroup:new{ align = "left" }
    for i, f in ipairs(opts.fields) do
        if i > 1 then
            rows[#rows + 1] = HorizontalSpan:new{ width = m.gap }
        end
        local raw = draft[f.key]
        local shown
        if f.format then
            shown = f.format(raw, f)
        else
            shown = tostring(raw or "")
            if shown == "" then shown = placeholder end
        end
        rows[#rows + 1] = FieldRow:new{
            label = f.label, value = shown,
            width = m.inner_w, height = m.row_h,
            callback = function() editField(f) end,
        }
    end
    for _i, hint in ipairs(opts.hints or {}) do
        rows[#rows + 1] = HorizontalSpan:new{ width = m.gap }
        rows[#rows + 1] = TextBoxWidget:new{
            text = hint, face = m.face_hint, width = m.inner_w,
            fgcolor = Blitbuffer.COLOR_GRAY,
        }
    end

    local card = VerticalGroup:new{ align = "left" }
    -- 标题行右侧加「✕」：保证任何情况下都有可见的关闭按钮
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

    local Modal = require("xread.xreadui.modal")
    dialog = Modal.show{
        frame = FrameContainer:new{
            bordersize = 2, color = Blitbuffer.COLOR_BLACK,
            background = Blitbuffer.COLOR_WHITE, radius = 8,
            padding = m.pad, margin = 0,
            card,
        },
        on_close = saveAndClose,
    }
    -- 用例钩子：面板真的建出了几行字段、标题是什么（只读，不影响渲染）
    dialog.field_count = #opts.fields
    dialog.panel_title = opts.title
    return dialog
end

return M