local Safe = require("xread.core.err").scope("readertoolbar")
local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local LineWidget = require("ui/widget/linewidget")
local OverlapGroup = require("ui/widget/overlapgroup")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local Timer = require("xread.core.timer")
local VerticalGroup = require("ui/widget/verticalgroup")
local Widget = require("ui/widget/widget")
local logger = require("logger")
local TransientGuard = require("xread.uikit.transient_guard")
local DialogTransition = require("xread.uikit.dialog_transition")
local Skin = require("xread.uikit.reader_skin")
local Tokens = require("xread.uikit.tokens")
local Prims = require("xread.uikit.ui_primitives")
local Ui = require("xread.uikit.ui_components")
local UiScale = require("xread.uikit.ui_scale")
local HeaderSpec = require("xread.uikit.header_spec")
local IconRegistry = require("xread.uikit.icon_registry")
local HeaderLayout = require("xread.uikit.home_header_layout")
local U = require("xread.uikit.util")
local Repaint = require("xread.uikit.repaint")
local Overlay = require("xread.uikit.overlay")
local Err = require("xread.core.err")
local Screen = Device.screen
local live_toolbar
local OffsetContainer = Prims.OffsetContainer
local TapBox = Prims.TapBox
local function centered_text(text, width, height, face, options)
    options = options or {}
    return Ui.textbox(tostring(text or ""), width, height, face, {
        bold = options.bold == true,
        alignment = "center",
        halign = "center",
        fgcolor = options.fgcolor or Blitbuffer.COLOR_BLACK,
    })
end
local function icon_box(icon, width, height, enabled, size)
    return Ui.icon(tostring(icon or ""), width, height, math.min(width, height, size or Skin.dp(22, 19, 30)), {
        icon_key = tostring(icon or ""),
        face = Tokens.tf("toolbar.title"),
        fgcolor = enabled ~= false and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_GRAY,
    })
end
local function circle_icon_button(icon, width, height, enabled, align)
    local circle = math.min(Skin.dp(36, 31, 46), math.floor(height * .78), math.floor(width * .78))
    local frame = Skin.frame(circle, circle, {
        bordersize = Skin.line("thin"), padding = 0, radius = math.floor(circle / 2),
        background = Blitbuffer.COLOR_WHITE,
        color = enabled ~= false and Blitbuffer.COLOR_GRAY or (Blitbuffer.COLOR_LIGHT_GRAY or Blitbuffer.COLOR_GRAY),
    }, icon_box(icon, circle, circle, enabled, math.floor(circle * .60)))
    -- 让它的可见右边缘 = 上下图标行末格图标的可见右边缘）。默认仍居中。
    if align == "right" then
        return Ui.align(frame, width, height, "right", "center")
    elseif align == "left" then
        return Ui.align(frame, width, height, "left", "center")
    end
    return CenterContainer:new{dimen = Geom:new{w = width, h = height}, frame}
end
local function dynamic_value(text, width, height, face, bold)
    local widget = TextWidget:new{
        text = tostring(text or ""),
        face = face,
        bold = bold == true,
        fgcolor = Blitbuffer.COLOR_BLACK,
    }
    return widget, CenterContainer:new{dimen = Geom:new{w = width, h = height}, widget}
end
local SliderBar = InputContainer:extend{
    dimen = nil,
    min = 0,
    max = 100,
    value = 0,
    track_w = 1,
    owner = nil,
    on_change = nil,
    value_widget = nil,
    value_suffix = "",
    last_refresh = 0,
    enabled = true,
}
function SliderBar:init()
    self.dimen = self.dimen or Geom:new{w = 1, h = 1}
    self.min = tonumber(self.min) or 0
    self.max = tonumber(self.max) or 100
    if self.max <= self.min then self.max = self.min + 1 end
    self.value = math.max(self.min, math.min(self.max, tonumber(self.value) or self.min))
    self.slide_dimen = Geom:new{x = 0, y = 0, w = math.max(1, self.track_w), h = self.dimen.h}
    self.ges_events = {
        TapSlide = {GestureRange:new{ges = "tap", range = self.slide_dimen}},
        PanSlide = {GestureRange:new{ges = "pan", range = self.slide_dimen}},
    }
end
function SliderBar:getSize() return Geom:new{w = self.dimen.w, h = self.dimen.h} end
function SliderBar:_ratio()
    return math.max(0, math.min(1, (self.value - self.min) / math.max(1, self.max - self.min)))
end
function SliderBar:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    self.slide_dimen.x, self.slide_dimen.y = x, y
    local track_h = math.max(1, Skin.line("medium"))
    local marker = Skin.dp(9, 8, 12)
    local bar_y = y + math.floor((self.dimen.h - track_h) / 2)
    local ratio = self:_ratio()
    local fill_w = math.floor(self.track_w * ratio)
    local marker_x = x + math.floor((self.track_w - marker) * ratio)
    local fill_color = self.enabled == false
        and (Blitbuffer.COLOR_LIGHT_GRAY or Blitbuffer.COLOR_GRAY)
        or Blitbuffer.COLOR_BLACK
    bb:paintRect(x, bar_y, self.track_w, track_h, Blitbuffer.COLOR_GRAY)
    if fill_w > 0 then bb:paintRect(x, bar_y, math.min(self.track_w, fill_w), track_h, fill_color) end
    bb:paintRect(marker_x, y + math.floor((self.dimen.h - marker) / 2), marker, marker, fill_color)
end
function SliderBar:_refresh(force)
    if not self.owner or self.owner.closed then return end
    local interval = Screen.low_pan_rate and .10 or .04
    -- 墙面时钟而不是 os.clock：后者是 CPU 时间，UI 卡住时不增长，
    -- 会把拖动刷新的节流窗口拖成几十秒（滑条看上去不跟手）
    local now = U.now()
    if not force and now - (tonumber(self.last_refresh) or 0) < interval then return end
    self.last_refresh = now
    local region=self.refresh_dimen or self.owner.panel_dimen
    if not region then return end
    UIManager:setDirty(self.owner, function() return "ui", Skin.expand_region(region, Skin.dp(2, 2, 3)) end)
end
function SliderBar:setValue(value, force)
    self.value = math.max(self.min, math.min(self.max, tonumber(value) or self.value))
    if self.value_widget and type(self.value_widget.setText) == "function" then
        self.value_widget:setText(tostring(math.floor(self.value + .5)) .. tostring(self.value_suffix or ""))
    end
    self:_refresh(force ~= false)
end
function SliderBar:_set_from_position(ges, force)
    if self.enabled == false then return true end
    if not (self.owner and self.owner._controls_ready==true) then return true end
    local pos = ges and ges.pos
    if not pos then return false end
    local ratio = math.max(0, math.min(1, (pos.x - self.dimen.x) / math.max(1, self.track_w)))
    local target = math.floor(self.min + ratio * (self.max - self.min) + .5)
    local actual = target
    if self.on_change then
        local ok, result = Safe.safe(self.on_change, target, force and "commit" or "drag")
        if not ok then
            logger.warn("[XRead][ReaderToolbar] slider action failed", tostring(result))
            return true
        end
        if result == false then return true end
        if tonumber(result) then actual = tonumber(result) end
    end
    self:setValue(actual, force)
    return true
end
function SliderBar:onTapSlide(_, ges) return self:_set_from_position(ges, true) end
function SliderBar:onPanSlide(_, ges)
    if not (self.owner and self.owner._controls_ready==true) then return true end
    local direction=tostring(ges and ges.direction or "")
    local horizontal=direction=="east" or direction=="west"
    local relative=ges and ges.relative
    if not horizontal and relative then
        local dx=math.abs(tonumber(relative.x) or 0)
        local dy=math.abs(tonumber(relative.y) or 0)
        horizontal=dx>=Skin.dp(8,6,12) and dx>dy*1.25
    end
    if not horizontal then return true end
    return self:_set_from_position(ges, false)
end
function SliderBar:handleEvent(event) return InputContainer.handleEvent(self, event) end
local function text_pixel_width(text, face, bold)
    -- 0.7.6：与首页顶栏共用文字测量，不再各自 new 一个 TextWidget。
    return HeaderSpec.measure(text, face, bold)
end
local function fit_line(text, width, face, bold, ellipsis)
    text = tostring(text or "")
    width = math.max(1, tonumber(width) or 1)
    if text_pixel_width(text, face, bold) <= width then return text end
    local suffix = ellipsis == false and "" or "…"
    local length = U.utf8_len(text)
    local low, high, best = 0, length, 0
    while low <= high do
        local middle = math.floor((low + high) / 2)
        local candidate = U.utf8_sub(text, 1, middle) .. suffix
        if text_pixel_width(candidate, face, bold) <= width then
            best = middle
            low = middle + 1
        else
            high = middle - 1
        end
    end
    return U.utf8_sub(text, 1, best) .. suffix
end
local function fit_two_lines(text, width, face, bold)
    text = tostring(text or ""):gsub("[\r\n]+", " ")
    if text_pixel_width(text, face, bold) <= width then return text end
    local length = U.utf8_len(text)
    local low, high, best = 1, length, 1
    while low <= high do
        local middle = math.floor((low + high) / 2)
        local candidate = U.utf8_sub(text, 1, middle)
        if text_pixel_width(candidate, face, bold) <= width then
            best = middle
            low = middle + 1
        else
            high = middle - 1
        end
    end
    local first = U.utf8_sub(text, 1, best)
    local rest = U.utf8_sub(text, best + 1)
    if rest == "" then return first end
    return first .. "\n" .. fit_line(rest, width, face, bold, true)
end
-- 0.7.4：顶栏度量与首页 header 同源（见 home/layout.lua:_build_header），
-- 避免工具栏与首页昵称 / Wi-Fi 水平错位。
local function header_icon_size() return HeaderSpec.icon_size() end
local function header_inner_pad() return HeaderSpec.inner_pad() end
local function header_icon_gap() return HeaderSpec.icon_gap() end
local function header_hit_width() return HeaderSpec.hit_width() end
-- 状态行每个格子的自然宽度：图标 + 图标/文字间距 + 文字 + 左右内边距。
-- 用它替代「按 weight 平分」，让相邻格子之间的空白完全一致。
local function entry_face(entry)
    if entry.face_token then return Tokens.tf(entry.face_token) end
    if entry.multiline then return Tokens.tf("toolbar.action_compact") end
    return Tokens.tf("tip.label")
end
local function status_intrinsic_width(entry, height, area_width)
    entry = type(entry) == "table" and entry or {}
    if entry.icon_only == true and entry.icon then
        return header_hit_width()
    end
    local icon_w = entry.icon and header_icon_size() or 0
    local gap = entry.icon and header_icon_gap() or 0
    local face = entry_face(entry)
    local label = tostring(entry.label or ""):gsub("[\r\n]+", " ")
    local tw = text_pixel_width(label, face, entry.bold ~= false or entry.alert == true)
    if entry.multiline then tw = math.ceil(tw * 0.62) end
    local cell = icon_w + gap + tw + header_inner_pad() * 2
    if entry.min_width then cell = math.max(cell, entry.min_width) end
    -- 0.7.4：昵称跟首页顶栏同一口径（最宽占内容区 32%，单行），
    -- 不再按 62% 折算成「两行高度」——那样 3 个汉字也会被挤成两行。
    -- 0.7.66：宽度改成固定量「三个中文字符」的样本串，昵称长短不再影响这一格，
    -- 两页昵称列宽与左右间距因此完全一致。
    if entry.nickname then
        local sample = text_pixel_width(U.NICKNAME_HEADER_SAMPLE, face, entry.bold ~= false or entry.alert == true)
            + header_inner_pad() * 2
        cell = U.nickname_cell_width(sample, area_width or sample)
    end
    return cell
end
local function status_item(entry, width, height, callback, hold_callback, owner, ref_key)
    entry = type(entry) == "table" and entry or {}
    local enabled = entry.enabled ~= false
    -- icon_only：只画图标、不占文字位（「更多」用它 —— 首页 header 就只有一个 ⋯，
    -- 以前这里图标 + 文字「更多」一起画，看起来像有两个「更多」）
    local icon_only = entry.icon_only == true and entry.icon ~= nil
    local icon_w = entry.icon and header_icon_size() or 0
    local gap = entry.icon and header_icon_gap() or 0
    local text_w = math.max(1, width - icon_w - gap)
    local text_align = entry.text_align or (entry.icon and "left" or "center")
    local bold = entry.bold ~= false or entry.alert == true
    local label_face = entry_face(entry)
    -- 一律单行：原来用 TextBoxWidget 自动折行，昵称一长就折成「首页 昵 / 称」，
    -- 看着像「首页」和昵称挤在一起。这里先按可用宽度截断，再补省略号。
    local function format_label(value)
        local raw = tostring(value or ""):gsub("[\r\n]+", " ")
        -- 0.7.66：昵称格固定三个中文字符宽，文字先按三字截断再单行排，
        -- 与首页 header 同一份截断规则（长昵称不会在正文里被画成「昵…」）。
        if entry.nickname then raw = U.nickname_header_text(raw) end
        if entry.multiline then return fit_two_lines(raw, text_w, label_face, bold) end
        return fit_line(raw, text_w, label_face, bold, true)
    end
    local tap = TapBox:new{
        dimen = Geom:new{w = width, h = height},
        enabled = enabled,
        callback = callback,
        hold_callback = hold_callback,
    }
    if icon_only then
        tap[1] = CenterContainer:new{
            dimen = Geom:new{w = width, h = height},
            icon_box(entry.icon, width, height, enabled, header_icon_size()),
        }
        return tap
    end
    -- multiline（Wi-Fi 这种要折成两行的）仍用 TextBoxWidget；其余一律 TextWidget
    -- 单行显示：TextBoxWidget 会自己折行，昵称稍长就变成「首页 昵 / 称」。
    local label_widget
    if entry.multiline then
        label_widget = TextBoxWidget:new{
            text = format_label(entry.label or ""),
            face = label_face,
            bold = bold,
            width = text_w,
            height_adjust = true,
            height_overflow_show_ellipsis = true,
            alignment = text_align,
            fgcolor = enabled and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_GRAY,
        }
    else
        label_widget = TextWidget:new{
            text = format_label(entry.label or ""),
            face = label_face,
            bold = bold,
            max_width = text_w,
            truncate_with_ellipsis = true,
            fgcolor = enabled and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_GRAY,
        }
    end
    local label_box = Ui.align(label_widget, text_w, height, text_align, "center")
    if owner and ref_key then
        owner._text_refs[ref_key] = label_widget
        owner._text_formatters[ref_key] = format_label
    end
    local icon_widget = entry.icon and icon_box(entry.icon, icon_w, height, enabled, Skin.dp(20, 17, 26)) or nil
    if owner and entry.icon_ref_key and icon_widget then
        owner._icon_refs = owner._icon_refs or {}
        owner._icon_refs[entry.icon_ref_key] = {
            widget = icon_widget, size = Skin.dp(20, 17, 26),
            enabled = enabled, key = entry.icon,
        }
    end
    local content = HorizontalGroup:new{
        align = "center",
        icon_widget or HorizontalSpan:new{width = 0},
        entry.icon and HorizontalSpan:new{width = gap} or HorizontalSpan:new{width = 0},
        label_box,
    }
    tap[1] = Ui.align(content, width, height, entry.content_align or "center", "center")
    return tap
end
local function plain_action_item(entry, width, height, activate, hold_activate)
    entry = type(entry) == "table" and entry or {}
    local enabled = entry.enabled ~= false
    -- The first reader action row mixes several SVG silhouettes. Give every
    -- icon the same canvas, then compensate only for each glyph's intrinsic
    -- whitespace so their visible strokes share one baseline and visual size.
    local icon_h = math.floor(height * .60)
    local label_h = math.max(1, height - icon_h)
    local base_icon_size = math.min(Skin.dp(31, 27, 40), math.floor(icon_h * .80))
    local icon_scale = math.max(.75, math.min(1.35, tonumber(entry.icon_scale) or 1))
    local icon_size = math.min(math.floor(icon_h * .94), math.floor(base_icon_size * icon_scale + .5))
    local icon_key = entry.icon or entry.icon_key
    if entry.active == true and entry.icon_on then icon_key = entry.icon_on
    elseif entry.icon_off then icon_key = entry.icon_off end
    local icon_widget = icon_box(icon_key, width, icon_h, enabled, icon_size)
    local nudge = tonumber(entry.icon_nudge_y) or 0
    if nudge ~= 0 then
        icon_widget = OffsetContainer:new{x_off = 0, y_off = math.floor(nudge), icon_widget}
    end
    local content = VerticalGroup:new{
        align = "center",
        icon_widget,
        centered_text(entry.label or "", width, label_h,
            Tokens.tf("toolbar.tab"), {
                bold = entry.active == true,
                fgcolor = enabled and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_GRAY,
            }),
    }
    local tap = TapBox:new{
        dimen = Geom:new{w = width, h = height},
        enabled = enabled,
        callback = function() activate(entry.callback, entry.label or "功能", entry.direct == true) end,
        hold_callback = entry.hold_callback and function() hold_activate(entry.hold_callback, entry.label or "功能") end or nil,
    }
    tap[1] = CenterContainer:new{dimen = Geom:new{w = width, h = height}, content}
    return tap
end
local Toolbar = InputContainer:extend{
    name = "xread_reader_toolbar",
    _xread_owned = true,
    _xread_transient = true,
    _xread_modal_surface = true,
    -- Full-screen gesture capture, partial opaque ink frame.
    covers_fullscreen = false,
    stop_events_propagation = true,
    opts = nil,
    closed = false,
    pending_action = nil,
    action_locked = false,
}
function Toolbar:handleEvent(event) return InputContainer.handleEvent(self, event) end
function Toolbar:_close(action, cancel_pending)
    if cancel_pending then
        self.pending_action = nil
    elseif action and not self.pending_action then
        self.pending_action = action
    end
    if self.closed then return true end
    self.closed = true
    -- 0.6.212：工具栏也走 Overlay 的统一关闭与真实栈兜底。
    Overlay.close(self, { channel = "toolbar" })
    return true
end
function Toolbar:_activate(action, label, direct)
    if self.closed or self.action_locked or self._controls_ready~=true then return true end
    self.action_locked = true
    logger.info("[XRead][ReaderToolbar] tapped", tostring(label or "unknown"))
    -- direct=true（首页、设置类面板）先以 repaint=false 摘面板并跳过 after_close；冻屏执行 action，再 resume 一次整体上屏。
    if direct == true and type(action) == "function" then
        self.pending_action = nil
        self.closed = true
        self._xread_skip_transition = true
        DialogTransition.cancel_pending(); Repaint.cancel_paint("dialog.restore")
        if live_toolbar == self then live_toolbar = nil end
        local freeze_gen = Repaint.suspend_render(3)
        Overlay.close(self, { channel = "toolbar", repaint = false })
        local ok, err = Err.safe("ui", "reader_toolbar.home_direct",
            { label = tostring(label or "unknown") }, action)
        if not ok then
            logger.warn("[XRead][ReaderToolbar] direct action failed",
                tostring(label or "unknown"), tostring(err))
        end
        if freeze_gen then
            -- 首页直返在夜间必须沿用 home_transition_mode() 的 full 清残影；
            -- 通用 resume 模式 [partial]/ui 会覆盖 HomeView.show 已请求的 full。
            local resume_mode = (direct == true and label == "首页")
                and Repaint.home_transition_mode() or nil
            Err.safe("ui", "reader_toolbar.resume_direct", nil,
                function() Repaint.resume_render(freeze_gen, resume_mode) end)
        else
            Err.safe("ui", "reader_toolbar.commit_direct", nil,
                function() Repaint.commit() end)
        end
        return true
    end
    return self:_close(action)
end
function Toolbar:_activate_hold(action, label)
    if self.closed or self.action_locked or self._controls_ready~=true then return true end
    self.action_locked = true
    logger.info("[XRead][ReaderToolbar] held", tostring(label or "unknown"))
    return self:_close(action)
end
function Toolbar:_inline(action, label, value_widget, suffix)
    if self.closed or self._controls_ready~=true or type(action) ~= "function" then return true end
    local ok, result = Safe.safe(action)
    if not ok then
        logger.warn("[XRead][ReaderToolbar] inline action failed", tostring(label or "unknown"), tostring(result))
        return true
    end
    if result ~= false and value_widget and type(value_widget.setText) == "function" and result ~= nil then
        value_widget:setText(tostring(result) .. tostring(suffix or ""))
    end
    Repaint.setDirty(self, function() return "ui", Skin.expand_region(self.panel_dimen, Skin.dp(2, 2, 3)) end)
    return true
end
function Toolbar:_divider(root, x, y, width, thickness)
    root[#root + 1] = OffsetContainer:new{
        x_off = x, y_off = y,
        Skin.divider(width, (Blitbuffer.COLOR_LIGHT_GRAY or Blitbuffer.COLOR_GRAY), thickness),
    }
end
function Toolbar:_top_status_row(root, header, x, y, width, height)
    header = type(header) == "table" and header or {}
    local has_bluetooth = header.bluetooth_visible == true
    local entries, callbacks, holds, ref_keys
    -- 昵称单独占一格（跟在「首页」后面那一格），不再拼进 home_label：
    -- 拼在一起时只要昵称稍长就会折行成「首页 昵 / 称」，看着像挤在一起。
    -- 「更多」只画 ⋯ 图标（icon_only），与首页 header 一致。
    if has_bluetooth then
        entries = {
            {icon = "home", label = header.home_label or "首页", enabled = type(header.home_callback) == "function", bold = true, weight = 1.0},
            {label = header.nickname_label or "", enabled = true, text_align = "center", bold = true, nickname = true, face_token = U.NICKNAME_HEADER_FACE, weight = 1.2},
            -- 0.7.66：Wi-Fi 只画图标（信息点开看弹窗），与首页 header 完全一致
            {icon = "wifi", icon_only = true, enabled = type(header.wifi_callback) == "function", weight = 1.1},
            {icon = "bluetooth", label = header.bluetooth_label or "蓝牙", enabled = type(header.bluetooth_callback) == "function", bold = true, weight = 1.0},
            {icon = "sync", label = header.sync_label or "同步", enabled = type(header.sync_callback) == "function", alert = header.sync_alert == true, bold = true, weight = 1.15},
            {icon = IconRegistry.batteryKey(header.battery_label or ""), icon_ref_key = "battery",
                label = header.battery_label or "", enabled = true, bold = true, weight = 1.05},
            {label = header.time_label or "", enabled = true, text_align = "center", bold = true, weight = 0.9},
            {icon = "menu", icon_only = true, enabled = type(header.more_callback) == "function", weight = 0.62},
        }
        callbacks = {
            function() self:_activate(header.home_callback, "首页", true) end,
            nil,
            function() self:_activate(header.wifi_callback, "Wi-Fi") end,
            function() self:_activate(header.bluetooth_callback, "蓝牙") end,
            function() self:_activate(header.sync_callback, "同步") end,
            nil,nil,
            function() self:_activate(header.more_callback, "更多") end,
        }
        holds = {
            type(header.home_hold_callback) == "function" and function() self:_activate_hold(header.home_hold_callback, "首页 设置") end or nil,
            nil,
            type(header.wifi_hold_callback) == "function" and function() self:_activate_hold(header.wifi_hold_callback, "Wi-Fi 设置") end or nil,
            type(header.bluetooth_hold_callback) == "function" and function() self:_activate_hold(header.bluetooth_hold_callback, "蓝牙设备") end or nil,
            nil,nil,nil,nil,
        }
        ref_keys = {"home","nickname","wifi","bluetooth","sync","battery","time","more"}
    else
        entries = {
            {icon = "home", label = header.home_label or "首页", enabled = type(header.home_callback) == "function", bold = true, weight = 1.0},
            {label = header.nickname_label or "", enabled = true, text_align = "center", bold = true, nickname = true, face_token = U.NICKNAME_HEADER_FACE, weight = 1.2},
            -- 0.7.66：Wi-Fi 只画图标（信息点开看弹窗），与首页 header 完全一致
            {icon = "wifi", icon_only = true, enabled = type(header.wifi_callback) == "function", weight = 1.1},
            {icon = "sync", label = header.sync_label or "同步", enabled = type(header.sync_callback) == "function", alert = header.sync_alert == true, bold = true, weight = 1.15},
            {icon = IconRegistry.batteryKey(header.battery_label or ""), icon_ref_key = "battery",
                label = header.battery_label or "", enabled = true, bold = true, weight = 1.05},
            {label = header.time_label or "", enabled = true, text_align = "center", bold = true, weight = 0.9},
            {icon = "menu", icon_only = true, enabled = type(header.more_callback) == "function", weight = 0.62},
        }
        callbacks = {
            function() self:_activate(header.home_callback, "首页", true) end,
            nil,
            function() self:_activate(header.wifi_callback, "Wi-Fi") end,
            function() self:_activate(header.sync_callback, "同步") end,
            nil,nil,
            function() self:_activate(header.more_callback, "更多") end,
        }
        holds = {
            type(header.home_hold_callback) == "function" and function() self:_activate_hold(header.home_hold_callback, "首页 设置") end or nil,
            nil,
            type(header.wifi_hold_callback) == "function" and function() self:_activate_hold(header.wifi_hold_callback, "Wi-Fi 设置") end or nil,
            nil,nil,nil,nil,
        }
        ref_keys = {"home","nickname","wifi","sync","battery","time","more"}
    end
    -- 0.7.6：排布算法与首页共用一个 HeaderLayout.arrange（自然宽度 + 均分空白）。
    -- 两端原本的边界策略用 opts 表达：正文不丢格、窄屏缩窄每格、末格顶到行尾。
    local count = #entries
    local min_gap = UiScale.dp(6, 5, 9)
    local items = {}
    for i, entry in ipairs(entries) do
        items[i] = {key = tostring(i), ref = i, width = status_intrinsic_width(entry, height, width)}
    end
    -- 首格（「首页」按钮）撑到与首页品牌格「阅读X」同宽；几何走 HeaderSpec.brand_width，
    -- 两页后面的格子才会落在同一列。0.7.66：格内内容也居中（与首页「阅读X」的居中一致），
    -- 否则宽格里「首页」贴左，昵称左侧的空白就比右侧大一截。
    if count > 1 then
        local brand_w = HeaderSpec.brand_width(height, HeaderSpec.title_face())
        if brand_w > items[1].width then items[1].width = brand_w end
    end
    local arranged = HeaderLayout.arrange(width, items, min_gap, {
        no_drop = true, shrink = true, no_remainder = true, last_fills = true,
    })
    for _, item in ipairs(arranged) do
        local index = item.ref
        root[#root + 1] = OffsetContainer:new{
            x_off = x + item.x, y_off = y,
            status_item(entries[index], item.width, height,
                callbacks[index], holds[index], self, ref_keys[index]),
        }
    end
end
function Toolbar:_title_row(root, header, x, y, width, height)
    header = type(header) == "table" and header or {}
    local tap = TapBox:new{
        dimen = Geom:new{w = width, h = height},
        enabled = type(header.book_callback) == "function",
        callback = function() self:_activate(header.book_callback, "当前书籍") end,
    }
    local title_box=centered_text(header.title or "正在阅读", width, height,
        Tokens.tf("toolbar.section"), {bold = true})
    if title_box and title_box[1] then self._text_refs.title=title_box[1] end
    tap[1] = title_box
    root[#root + 1] = OffsetContainer:new{x_off = x, y_off = y, tap}
end
function Toolbar:_chapter_row(root, header, x, y, width, height)
    header = type(header) == "table" and header or {}
    -- 左格放章节名，要能放下「第002章 拜师徐庶」这种 8-10 字标题；
    -- 原来只给 20%，标题一长就折成两行（截图里「第002章 拜师徐 / 庶」）。
    -- 中格章号固定「第 N / M 章」，右格百分比贴右，三段左右贴齐内容区。
    local left_w = math.floor(width * .34)
    local middle_w = math.floor(width * .36)
    local right_w = width - left_w - middle_w
    local chapter = TapBox:new{
        dimen = Geom:new{w = left_w, h = height},
        enabled = type(header.chapter_callback) == "function",
        callback = function() self:_activate(header.chapter_callback, "目录") end,
    }
    -- 章节名严格单行：先按可用宽度截断再交给 TextWidget（不会自动折行）
    local chapter_text = fit_line(tostring(header.chapter_label or "☰ 目录"), left_w,
        Tokens.tf("toolbar.action"), true)
    -- 章节名左对齐（用户要求）：原来在 34% 的格子里居中，短标题「第3章 报仇」
    -- 会飘到中间，和上面的书名、下面的正文都不是一条竖线。左对齐后贴着内容区左边缘。
    local chapter_box=Ui.text(chapter_text, left_w, height,
        Tokens.tf("toolbar.action"), {alignment = "left", halign = "left", bold = true})
    if chapter_box and chapter_box[1] then self._text_refs.chapter=chapter_box[1] end
    chapter[1] = chapter_box
    local location_face = Tokens.tf("toolbar.location")
    local location_text = fit_line(tostring(header.location_label or "当前阅读位置"), middle_w,
        location_face, false)
    local location_box=Ui.text(location_text, middle_w, height,
        location_face, {alignment = "center", halign = "center", bold = false,
            fgcolor = Blitbuffer.COLOR_BLACK})
    if location_box and location_box[1] then self._text_refs.location=location_box[1] end
    local location = TapBox:new{dimen = Geom:new{w = middle_w, h = height}, enabled = false}
    location[1] = location_box
    local progress = TapBox:new{
        dimen = Geom:new{w = right_w, h = height},
        enabled = false,
    }
    -- 进度百分比只作展示，后面的「›」入口按钮去掉（不需要从这里进入阅读记录）
    local progress_text=tostring(header.progress_label or "")
    local progress_box=Ui.text(progress_text, right_w, height,
        Tokens.tf("toolbar.chapter"), {alignment = "right", halign = "right", bold = true})
    if progress_box and progress_box[1] then self._text_refs.progress=progress_box[1] end
    progress[1] = progress_box
    root[#root + 1] = OffsetContainer:new{x_off = x, y_off = y, HorizontalGroup:new{align = "center", chapter, location, progress}}
end
function Toolbar:_content_row(root, entries, x, y, width, height)
    entries = type(entries) == "table" and entries or {}
    local count = math.max(1, #entries)
    local cell_w = math.floor(width / count)
    for index, entry in ipairs(entries) do
        local cell_x = x + (index - 1) * cell_w
        local actual_w = index == count and (x + width - cell_x) or cell_w
        root[#root + 1] = OffsetContainer:new{
            x_off = cell_x, y_off = y,
            plain_action_item(entry, actual_w, height,
                function(action, label, direct) self:_activate(action, label, direct) end,
                function(action, label) self:_activate_hold(action, label) end),
        }
    end
end
function Toolbar:_stepper(root, setting, x, y, width, height, ref_key, label_halign, plus_align)
    setting = type(setting) == "table" and setting or {}
    local label_w = math.floor(width * .29)
    local button_w = math.max(Skin.dp(42, 36, 54), math.floor(width * .17))
    local value_w = math.max(1, width - label_w - button_w * 2)
    local face = Tokens.tf("toolbar.menu_label")
    local value_widget, value_container = dynamic_value(setting.value or "", value_w, height, face, true)
    if ref_key then self._text_refs[ref_key]=value_widget end
    local label_tap = TapBox:new{
        dimen = Geom:new{w = label_w, h = height},
        enabled = type(setting.callback) == "function",
        callback = function() self:_activate(setting.callback, setting.label or "设置", setting.direct == true) end,
    }
    -- 内缩，「字号/行距」文字左边缘就与上下图标行的首格图标左边缘齐平）。
    -- 默认仍居中，其它调用点行为不变。
    local lalign = label_halign or "center"
    label_tap[1] = Ui.textbox(tostring(setting.label or ""), label_w, height, face, {alignment = lalign, halign = lalign, bold = true})
    local minus = TapBox:new{
        dimen = Geom:new{w = button_w, h = height},
        enabled = type(setting.on_decrease) == "function",
        callback = function() self:_inline(setting.on_decrease, tostring(setting.label or "") .. "-", value_widget) end,
    }
    minus[1] = circle_icon_button("minus", button_w, height, true)
    local plus = TapBox:new{
        dimen = Geom:new{w = button_w, h = height},
        enabled = type(setting.on_increase) == "function",
        callback = function() self:_inline(setting.on_increase, tostring(setting.label or "") .. "+", value_widget) end,
    }
    plus[1] = circle_icon_button("plus", button_w, height, true, plus_align)
    root[#root + 1] = OffsetContainer:new{
        x_off = x, y_off = y,
        HorizontalGroup:new{align = "center", label_tap, minus, value_container, plus},
    }
end
function Toolbar:_typeset_row(root, typeset, x, y, width, height)
    typeset = type(typeset) == "table" and typeset or {}
    -- 与「目录/缓存/下载/删除/书架」及「夜晚/前光/刷新/书源/设置」5 等分格逐列对齐（本地书书源置灰仍占位）：
-- 按半格 edge=(cell-icon)/2 内缩，组间留白；label 左对齐（见 _stepper）。
    local cell = math.floor(width / 5)
    local icon = math.min(Skin.dp(31, 27, 40), math.floor(height * .80))
    local edge = math.max(0, math.floor((cell - icon) / 2))
    local inner_w = math.max(1, width - edge * 2)
    local group_gap = math.min(Skin.dp(78, 64, 96), math.floor(inner_w * .12))
    local group_w = math.max(1, math.floor((inner_w - group_gap) / 2))
    self:_stepper(root, typeset.font or {}, x + edge, y, group_w, height, "font_value", "left")
    self:_stepper(root, typeset.spacing or {}, x + edge + inner_w - group_w, y, group_w, height,
        "spacing_value", "left", "right")
end
function Toolbar:_light_row(root, setting, x, y, width, height)
    if type(setting) ~= "table" then return end
    local enabled = setting.enabled ~= false
    local label_w = math.max(Skin.dp(132, 112, 170), math.floor(width * .25))
    local button_w = Skin.dp(50, 43, 64)
    local gap = Skin.dp(9, 7, 12)
    local slider_w = math.max(1, width - label_w - button_w * 2 - gap * 2)
    local icon_w = Skin.dp(36, 31, 46)
    local icon_size = Skin.dp(24, 20, 31)
    local light_icon = setting.icon or (setting.active == true and "frontlight-on" or "frontlight-off")
    local value_text_w = Skin.dp(46, 39, 58)
    local label_text_w = math.max(1, label_w - icon_w - value_text_w)
    local value_widget = TextWidget:new{
        text = tostring(math.floor((tonumber(setting.value) or 0) + .5)),
        face = Tokens.tf("toolbar.menu_item"),
        bold = true,
        fgcolor = enabled and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_GRAY,
    }
    local label_content = HorizontalGroup:new{
        align = "center",
        icon_box(light_icon, icon_w, height, enabled, icon_size),
        Ui.textbox(tostring(setting.label or ""), label_text_w, height,
            Tokens.tf("toolbar.menu_hint"), {alignment = "left", halign = "left", bold = true}),
        CenterContainer:new{dimen = Geom:new{w = value_text_w, h = height}, value_widget},
    }
    local label = TapBox:new{dimen = Geom:new{w = label_w, h = height}, enabled = false}
    label[1] = label_content
    local slider = SliderBar:new{
        dimen = Geom:new{w = slider_w, h = height},
        track_w = slider_w,
        min = tonumber(setting.min) or 0,
        max = tonumber(setting.max) or 100,
        value = tonumber(setting.value) or 0,
        owner = self,
        value_widget = value_widget,
        on_change = function(target, interaction)
            if type(setting.on_set) ~= "function" then return target end
            local result = setting.on_set(target, interaction)
            if result == false then return false end
            return tonumber(result) or target
        end,
    }
    slider.refresh_dimen=Geom:new{x=x,y=y,w=width,h=height}
    local slider_key=tostring(setting.icon or "frontlight")
    self._sliders[slider_key]=slider
    local function adjust(callback, direction)
        if type(callback) ~= "function" then return end
        local ok, result = Safe.safe(callback)
        if not ok then
            logger.warn("[XRead][ReaderToolbar] light step failed", tostring(direction), tostring(result))
            return
        end
        if result ~= false then slider:setValue(tonumber(result) or slider.value, true) end
    end
    local minus = TapBox:new{
        dimen = Geom:new{w = button_w, h = height}, enabled = enabled and type(setting.on_decrease) == "function",
        callback = function() adjust(setting.on_decrease, "-") end,
    }
    minus[1] = circle_icon_button("minus", button_w, height, enabled)
    local plus = TapBox:new{
        dimen = Geom:new{w = button_w, h = height}, enabled = enabled and type(setting.on_increase) == "function",
        callback = function() adjust(setting.on_increase, "+") end,
    }
    plus[1] = circle_icon_button("plus", button_w, height, enabled)
    root[#root + 1] = OffsetContainer:new{
        x_off = x, y_off = y,
        HorizontalGroup:new{
            align = "center",
            label,
            minus,
            HorizontalSpan:new{width = gap},
            slider,
            HorizontalSpan:new{width = gap},
            plus,
        },
    }
end
function Toolbar:_device_row(root, entries, x, y, width, height)
    entries = type(entries) == "table" and entries or {}
    local count = math.max(1, #entries)
    -- 与上一行「目录/缓存/下载/删除/书架」（5 格）共用同一套格宽：
    -- 首项和末项的图标中心因此上下对齐，中间几项均匀铺开。
    -- 原来这一行按 4 等分，第一项比上一行的第一项更靠里，看着整排都错位。
    local item_w = math.floor(width / 5)
    if count >= 5 then item_w = math.floor(width / count) end
    local gap = 0
    if count > 1 then
        gap = math.floor((width - item_w * count) / (count - 1))
    end
    for index, entry in ipairs(entries) do
        local cell_x = x + (index - 1) * (item_w + gap)
        local actual_w = index == count and math.max(1, x + width - cell_x) or item_w
        root[#root + 1] = OffsetContainer:new{
            x_off = cell_x, y_off = y,
            -- 与上一行图标行同款渲染：原来这行用小图标 + 小字，和上面 5 个大图标
            -- 上下对照显得参差不齐；统一视觉重量后整块更整齐。
            plain_action_item(entry, actual_w, height,
                function(action, label, direct) self:_activate(action, label, direct) end,
                function(action, label) self:_activate_hold(action, label) end),
        }
    end
end
function Toolbar:_build_content()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local portrait = sw < sh
    local side_pad = math.max(Skin.dp(16, 13, 25), math.floor(sw * .025))
    -- 0.7.4：上内边距与首页顶栏的 margin 用同一公式。原来这里是 dp(5,4,8)，
    -- 正文顶栏文字整体比首页高 8px，同一个昵称在首页和正文不在同一条水平线上。
    local top_pad = HeaderSpec.top_pad(sw, sh)
    local bottom_pad = Skin.dp(6, 5, 9)
    local content_w = math.max(1, sw - side_pad * 2)
    local divider_h = math.max(1, Skin.line("thin"))
    -- 0.7.4：顶栏状态行的行高与首页 header 用同一公式（原公式 dp(54,47,69)/sh*.047
    -- 比首页矮 2px，昵称居中后整体比首页高一行文字的距离，两页看着不齐）。
    -- 改这里必须同步 home/layout.lua 的 header_h，用例 159 会断言两处公式一致。
    local status_h = HeaderSpec.row_height(sh, portrait)
    local title_h = math.max(Skin.dp(54, 46, 69), math.floor(sh * (portrait and .046 or .072)))
    local chapter_h = math.max(Skin.dp(44, 38, 57), math.floor(sh * (portrait and .038 or .058)))
    local content_h = math.max(Skin.dp(76, 65, 97), math.floor(sh * (portrait and .064 or .094)))
    local typeset_h = math.max(Skin.dp(54, 46, 69), math.floor(sh * (portrait and .046 or .069)))
    local light_h = math.max(Skin.dp(54, 46, 69), math.floor(sh * (portrait and .046 or .069)))
    -- 设备行与图标行同高、同款图标：原来设备行更矮、图标更小，与上面 5 个
    -- 大图标上下对照显得乱；统一后两行图标大小/间距一致，整块面板更规整。
    local device_h = content_h
    local header = type(self.opts.header) == "table" and self.opts.header or {}
    local actions = type(self.opts.actions) == "table" and self.opts.actions or {}
    local typeset = type(self.opts.typeset) == "table" and self.opts.typeset or {}
    local frontlight = type(self.opts.frontlight) == "table" and self.opts.frontlight or nil
    local warmth = type(self.opts.warmth) == "table" and self.opts.warmth or nil
    local devices = type(self.opts.device_actions) == "table" and self.opts.device_actions or {}
    local row_count = 5 + (frontlight and 1 or 0) + (warmth and 1 or 0) + (#devices > 0 and 1 or 0)
    local panel_h = top_pad + status_h + title_h + chapter_h + content_h + typeset_h
        + (frontlight and light_h or 0) + (warmth and light_h or 0) + (#devices > 0 and device_h or 0)
        + divider_h * math.max(0, row_count - 1) + bottom_pad
    panel_h = math.min(sh - Skin.dp(18, 15, 28), panel_h)
    self.dimen = Geom:new{x = 0, y = 0, w = sw, h = sh}
    self.panel_h = panel_h
    self.panel_dimen = Geom:new{x = 0, y = 0, w = sw, h = panel_h}
    local root = OverlapGroup:new{dimen = self.dimen:copy(), allow_mirroring = false}
    root[#root + 1] = OffsetContainer:new{
        x_off = 0, y_off = 0,
        Skin.frame(sw, panel_h, {
            bordersize = 0, padding = 0, radius = 0,
            background = Blitbuffer.COLOR_WHITE, color = Blitbuffer.COLOR_WHITE,
        }, Widget:new{dimen = Geom:new{w = 1, h = 1}}),
    }
    local y = top_pad
    self:_top_status_row(root, header, side_pad, y, content_w, status_h)
    y = y + status_h
    self:_divider(root, side_pad, y, content_w, divider_h); y = y + divider_h
    self:_title_row(root, header, side_pad, y, content_w, title_h)
    y = y + title_h
    self:_divider(root, side_pad, y, content_w, divider_h); y = y + divider_h
    self:_chapter_row(root, header, side_pad, y, content_w, chapter_h)
    y = y + chapter_h
    self:_divider(root, side_pad, y, content_w, divider_h); y = y + divider_h
    self:_content_row(root, actions, side_pad, y, content_w, content_h)
    y = y + content_h
    self:_divider(root, side_pad, y, content_w, divider_h); y = y + divider_h
    self:_typeset_row(root, typeset, side_pad, y, content_w, typeset_h)
    y = y + typeset_h
    if frontlight then
        self:_divider(root, side_pad, y, content_w, divider_h); y = y + divider_h
        self:_light_row(root, frontlight, side_pad, y, content_w, light_h)
        y = y + light_h
    end
    if warmth then
        self:_divider(root, side_pad, y, content_w, divider_h); y = y + divider_h
        self:_light_row(root, warmth, side_pad, y, content_w, light_h)
        y = y + light_h
    end
    if #devices > 0 then
        self:_divider(root, side_pad, y, content_w, divider_h); y = y + divider_h
        self:_device_row(root, devices, side_pad, y, content_w, device_h)
        y = y + device_h
    end
    root[#root + 1] = OffsetContainer:new{
        x_off = 0, y_off = panel_h - math.max(1, Skin.line("thin")),
        LineWidget:new{background = Blitbuffer.COLOR_DARK_GRAY, dimen = Geom:new{w = sw, h = math.max(1, Skin.line("thin"))}},
    }
    self[1] = root
end
function Toolbar:_signature(opts)
    opts=type(opts)=="table" and opts or {}
    return table.concat({
        opts.frontlight and "f1" or "f0",
        opts.warmth and "w1" or "w0",
        (type(opts.header)=="table" and opts.header.bluetooth_visible==true) and "bt1" or "bt0",
        tostring(#(type(opts.actions)=="table" and opts.actions or {})),
        tostring(#(type(opts.device_actions)=="table" and opts.device_actions or {})),
        tostring(Screen:getWidth()),tostring(Screen:getHeight()),
        tostring(UiScale.getDisplayMode and UiScale.getDisplayMode() or "standard"),
        tostring(UiScale.getFontName and UiScale.getFontName() or ""),
    },"|")
end
local function set_ref(ref,value,formatter)
    if not (ref and type(ref.setText)=="function") then return false end
    local text=type(formatter)=="function" and formatter(value) or tostring(value or "")
    if tostring(ref.text or "")==text then return false end
    ref:setText(text)
    return true
end
function Toolbar:refreshFrontlightState()
    local changed=false
    for _,key in ipairs({"frontlight","warmth"}) do
        local setting=type(self.opts[key])=="table" and self.opts[key] or nil
        local slider=self._sliders and self._sliders[key] or nil
        if setting and slider and type(setting.get_value)=="function" then
            local ok,value=Safe.safe(setting.get_value)
            if ok and tonumber(value) then
                slider:setValue(tonumber(value),false)
                changed=true
            end
        end
    end
    if changed and self.panel_dimen then
        Repaint.setDirty(self,function() return "ui",Skin.expand_region(self.panel_dimen,Skin.dp(2,2,3)) end)
    end
    return changed
end
function Toolbar:updateFromOptions(opts)
    opts=type(opts)=="table" and opts or {}
    if self:_signature(opts)~=self._layout_signature then return false end
    self.opts=opts
    self.closed=false
    self.action_locked=false
    self._controls_ready=false
    UIManager:nextTick(function() if not self.closed and live_toolbar==self then self._controls_ready=true end end)
    self.pending_action=nil
    local header=type(opts.header)=="table" and opts.header or {}
    -- 0.7.89：setText 只改内容不自动标脏；记录实际变化的文本，统一走面板局部刷新。
    local text_changed=false
    -- 0.7.66：Wi-Fi 改为纯图标（信息在弹窗里），这里不再刷 Wi-Fi 文案。
    text_changed=set_ref(self._text_refs.bluetooth,header.bluetooth_label or "蓝牙",self._text_formatters.bluetooth) or text_changed
    text_changed=set_ref(self._text_refs.sync,header.sync_label or "同步",self._text_formatters.sync) or text_changed
    text_changed=set_ref(self._text_refs.time,header.time_label or "") or text_changed
    text_changed=set_ref(self._text_refs.battery,header.battery_label or "") or text_changed
    -- 0.7.83：电量跨档时原地替换电池 SVG（三格 -> 两格 -> 一格）。
    local icon_changed=false
    local icon_refs=type(self._icon_refs)=="table" and self._icon_refs or {}
    local battery_ref=icon_refs.battery
    if battery_ref and battery_ref.widget then
        local key=IconRegistry.batteryKey(header.battery_label or "")
        if key~=battery_ref.key then
            if Ui.set_icon(battery_ref.widget,key,battery_ref.size,{
                face=Tokens.tf("toolbar.title"),
                fgcolor=battery_ref.enabled~=false and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_GRAY,
            }) then
                battery_ref.key=key
                icon_changed=true
            end
        end
    end
    text_changed=set_ref(self._text_refs.home,header.home_label or "首页") or text_changed
    text_changed=set_ref(self._text_refs.nickname,header.nickname_label or "",self._text_formatters.nickname) or text_changed
    text_changed=set_ref(self._text_refs.more,header.more_label or "更多") or text_changed
    text_changed=set_ref(self._text_refs.title,header.title or "正在阅读") or text_changed
    text_changed=set_ref(self._text_refs.chapter,header.chapter_label or "☰ 目录") or text_changed
    text_changed=set_ref(self._text_refs.location,header.location_label or "当前阅读位置") or text_changed
    local progress=tostring(header.progress_label or "")
    text_changed=set_ref(self._text_refs.progress,progress) or text_changed
    local typeset=type(opts.typeset)=="table" and opts.typeset or {}
    text_changed=set_ref(self._text_refs.font_value,typeset.font and typeset.font.value or "") or text_changed
    text_changed=set_ref(self._text_refs.spacing_value,typeset.spacing and typeset.spacing.value or "") or text_changed
    if self._sliders.frontlight and opts.frontlight then
        self._sliders.frontlight.value=tonumber(opts.frontlight.value) or self._sliders.frontlight.value
        if self._sliders.frontlight.value_widget then
            self._sliders.frontlight.value_widget:setText(tostring(math.floor(self._sliders.frontlight.value+.5)))
        end
    end
    if self._sliders.warmth and opts.warmth then
        self._sliders.warmth.value=tonumber(opts.warmth.value) or self._sliders.warmth.value
        if self._sliders.warmth.value_widget then
            self._sliders.warmth.value_widget:setText(tostring(math.floor(self._sliders.warmth.value+.5)))
        end
    end
    if (icon_changed or text_changed) and self.panel_dimen then
        Repaint.setDirty(self,function() return "ui",Skin.expand_region(self.panel_dimen,Skin.dp(2,2,3)) end)
    end
    return true
end
function Toolbar:init()
    self.opts = self.opts or {}
    self.action_locked = false
    self._controls_ready=false
    self._text_refs={}
    self._text_formatters={}
    self._icon_refs={}
    self._sliders={}
    self._layout_signature=self:_signature(self.opts)
    self:_build_content()
    self.ges_events = {
        TapDismiss = {GestureRange:new{ges = "tap", range = self.dimen}},
        SwipeDismiss = {GestureRange:new{ges = "swipe", range = self.dimen}},
    }
    if Device:hasKeys() and Device.input and Device.input.group and Device.input.group.Back then
        self.key_events = {Close = {{Device.input.group.Back}}}
    end
end
function Toolbar:onTapDismiss(_, ges)
    -- 中部连点呼面板时，第一下把面板放进窗口栈，第二下（往往 <0.3s）会落到
    -- 本 widget 的 TapDismiss 上，把刚开的面板立刻关掉：真机手感就是
    -- 「点中部面板闪一下/要连点好几次才出来，不跟手」。
    -- 用 scheduleIn 计时（真实时间），不用 os.clock（LuaJIT 下是 CPU 时间，空闲时几乎不走）。
    if self._swallow_dismiss then return true end
    local pos = ges and ges.pos
    if pos and (pos.y < 0 or pos.y > self.panel_h or pos.x < 0 or pos.x > self.panel_dimen.w) then
        logger.info("[XRead][ReaderToolbar] dismiss tap", "x=" .. tostring(pos.x), "y=" .. tostring(pos.y), "panel_h=" .. tostring(self.panel_h))
        return self:_close()
    end
    -- 0.7.92：点面板内部空白不关闭，并吞掉事件避免落到下层正文触发翻页。
    return true
end
function Toolbar:onSwipeDismiss(_, ges)
    if ges and ges.direction == "north" then return self:_close() end
    return false
end
function Toolbar:onClose() return self:_close() end
function Toolbar:onShow()
    self._controls_ready=false
    self._swallow_dismiss=true
    Timer.after(Timer.key_for(self, "swallow_dismiss"), 0.6, function()
        if not self.closed then self._swallow_dismiss=false end
    end)
    UIManager:nextTick(function()
        if not self.closed and live_toolbar==self then self._controls_ready=true end
    end)
    Repaint.setDirty(self, function() return "ui", Skin.expand_region(self.panel_dimen, Skin.dp(2, 2, 3)) end)
end
function Toolbar:onCloseWidget()
    local region = self.panel_dimen and Skin.expand_region(self.panel_dimen, Skin.dp(2, 2, 3)) or nil
    local action = self.pending_action
    self.pending_action = nil
    self.closed = true
    if live_toolbar == self then live_toolbar = nil end
    if self._xread_skip_transition then
        self._xread_skip_transition = nil
        return
    end
    DialogTransition.after_close(region, action, "ReaderToolbar")
end
local M = {}
function M.close()
    if live_toolbar and not live_toolbar.closed then live_toolbar:_close(nil, true) end
    live_toolbar = nil
end
function M.isOpen()
    return (live_toolbar and not live_toolbar.closed) and true or false
end
function M.refreshFrontlight()
    if live_toolbar and not live_toolbar.closed and type(live_toolbar.refreshFrontlightState)=="function" then
        return live_toolbar:refreshFrontlightState()
    end
    return false
end
-- 换书/切书源后同步标题：面板还开着时，用最新的 header 原地刷新文本，
-- 不必关掉再重建（重建会让用户觉得工具栏闪了一下）。签名不变时只更新文字。
function M.refreshHeader(header)
    if not (live_toolbar and not live_toolbar.closed and type(live_toolbar.updateFromOptions)=="function") then
        return false
    end
    local opts = live_toolbar.opts or {}
    local merged = {}
    for k, v in pairs(opts) do merged[k] = v end
    local h = {}
    for k, v in pairs(type(opts.header) == "table" and opts.header or {}) do h[k] = v end
    for k, v in pairs(type(header) == "table" and header or {}) do h[k] = v end
    merged.header = h
    local ok = Safe.safe(live_toolbar.updateFromOptions, live_toolbar, merged)
    return ok and true or false
end
function M.invalidate()
    M.close()
    return true
end
function M.prepare(opts,key)
    -- Keep prewarm side-effect free: validate data only, never retain a Widget.
    opts=opts or {}
    key=tostring(key or "reader")
    return true,nil
end
function M.show(opts,key)
    TransientGuard.close_all()
    local started=os.clock()
    M.close()
    key=tostring(key or "reader")
    local ok,toolbar=Safe.safe(Toolbar.new,Toolbar,{opts=opts or {}})
    if not ok or not toolbar then return nil,tostring(toolbar) end
    local built=os.clock()
    toolbar.cache_key=key
    toolbar.closed=false
    live_toolbar=toolbar
    -- 「ui」要等一次完整局部刷新才可见，手感就是慢半拍。默认先用 fast（A2）把内容
    -- 立刻砸到屏上，再在 0.5s 后用 ui 精修一次；清晰度最终一致，但首帧快得多。
    local rt = tostring((opts or {}).refresh or "fast")
    -- 0.6.212：通道化 + 统一真实栈兜底；保留原来的 fast/ui 首帧策略。
    local shown,show_err=Safe.safe(Overlay.show, toolbar, {
        channel = "toolbar",
        commit = false,
        show_mode = rt,
        show_dimen = toolbar.panel_dimen,
    })
    if not shown then
        live_toolbar=nil
        return nil,tostring(show_err or "show failed")
    end
    logger.info("[XRead][ReaderToolbar] build timing",
        "reused=", "false",
        "build_ms=",tostring(math.floor((built-started)*1000+.5)),
        "submit_ms=",tostring(math.floor((os.clock()-built)*1000+.5)))
    return toolbar
end
-- 0.7.28：复用阅读工具栏的前光滑条控件，供「插件管理」页的「亮度调节」区域使用。
-- 仅显示图标 + 减号 + 滑条 + 加号，不带标签/数值文字；不依赖阅读工具栏实例。
function M.buildLightControl(opts)
    opts = opts or {}
    local width = math.max(120, math.floor(tonumber(opts.width) or 300))
    local height = math.max(36, math.floor(tonumber(opts.height) or Skin.dp(56, 48, 64)))
    local min_v = tonumber(opts.min) or 0
    local max_v = tonumber(opts.max) or 100
    if max_v <= min_v then max_v = min_v + 1 end
    local value = math.max(min_v, math.min(max_v, tonumber(opts.value) or min_v))
    local gap = Skin.dp(9, 7, 12)
    local icon_w = math.min(Skin.dp(36, 31, 46), math.floor(height * .82))
    local btn = math.max(24, math.min(Skin.dp(50, 43, 56), height - 4))
    local track_w = math.max(40, width - icon_w - btn * 2 - gap * 4)
    local enabled = opts.enabled ~= false
    local active = opts.active == true
    local icon_size = math.floor(icon_w * .68)
    local function icon_opts(key)
        return {
            icon_key = key,
            face = Tokens.tf("toolbar.title"),
            fgcolor = enabled and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_GRAY,
        }
    end
    local function bulb_key(on) return on and "frontlight-on" or "frontlight-off" end
    local control
    local slider
    local function repaint_control()
        if control and control.owner and not control.closed then
            Repaint.setDirty(control.owner, Repaint.panel_mode())
        end
    end
    local on_change = function(target, phase)
        if type(opts.on_change) == "function" then
            local ok, res = Safe.safe(opts.on_change, target, phase)
            if ok and res ~= false and tonumber(res) then return tonumber(res) end
            if not ok then logger.warn("[XRead][ReaderToolbar] light change failed", tostring(res)) end
        end
        return target
    end
    local initial_key = bulb_key(active)
    local bulb_align = Ui.icon(initial_key, icon_w, height, icon_size, icon_opts(initial_key))
    local function apply_active(on)
        on = on == true
        local key = bulb_key(on)
        active = on
        Ui.set_icon(bulb_align, key, icon_size, icon_opts(key))
        if control then
            control.active = on
            control.icon_key = key
        end
    end
    local bulb = TapBox:new{
        dimen = Geom:new{w = icon_w, h = height},
        enabled = enabled and type(opts.on_toggle) == "function",
        callback = function()
            if not control or control.closed then return end
            local ok, res = Safe.safe(opts.on_toggle)
            if not ok or res == nil then return end
            local new_active, new_value
            if type(res) == "table" then
                if res.on ~= nil then new_active = res.on == true end
                if res.value ~= nil then new_value = tonumber(res.value) end
            else
                new_active = res == true
            end
            if new_active ~= nil then apply_active(new_active) end
            if new_value and slider then slider:setValue(new_value, false) end
            repaint_control()
        end,
    }
    bulb[1] = bulb_align
    slider = SliderBar:new{
        dimen = Geom:new{w = track_w, h = height},
        track_w = track_w,
        min = min_v, max = max_v, value = value,
        enabled = enabled,
        on_change = on_change,
    }
    local function step(delta)
        if not enabled then return end
        local target = math.max(min_v, math.min(max_v, (tonumber(slider.value) or value) + delta))
        local actual = on_change(target, "commit")
        slider:setValue(actual or target, true)
    end
    local minus = TapBox:new{
        dimen = Geom:new{w = btn, h = height},
        enabled = enabled,
        callback = function()
            if control and control.closed then return end
            step(-1)
        end,
    }
    minus[1] = circle_icon_button("minus", btn, height, enabled)
    local plus = TapBox:new{
        dimen = Geom:new{w = btn, h = height},
        enabled = enabled,
        callback = function()
            if control and control.closed then return end
            step(1)
        end,
    }
    plus[1] = circle_icon_button("plus", btn, height, enabled)
    local row = HorizontalGroup:new{
        align = "center",
        bulb,
        HorizontalSpan:new{ width = gap },
        minus,
        HorizontalSpan:new{ width = gap },
        slider,
        HorizontalSpan:new{ width = gap },
        plus,
    }
    control = InputContainer:new{
        dimen = Geom:new{w = width, h = height},
        [1] = row,
        slider = slider,
        bulb = bulb,
        minus = minus,
        plus = plus,
        active = active,
        icon_key = initial_key,
        _controls_ready = true,
        closed = false,
        setActive = function(self, on)
            local changed = (active ~= (on == true))
            if changed then apply_active(on == true) end
            return changed
        end,
        setValue = function(self, v, force)
            local actual = math.max(min_v, math.min(max_v, tonumber(v) or value))
            slider:setValue(actual, force ~= false)
            return actual
        end,
    }
    -- 滑条需要顶层浮层作为 owner（UIManager:setDirty 只认窗口栈里的 widget）；
    -- 面板建好后再 bind，未绑定时使用自身（无区域则跳过刷新，不报错）。
    control.bind = function(self, owner)
        self.owner = owner
        slider.owner = owner or self
        return self
    end
    slider.owner = control
    control.panel_dimen = control.dimen
    return control
end
return M
