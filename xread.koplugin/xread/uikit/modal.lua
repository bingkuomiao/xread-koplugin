-- xread.koplugin/xread/uikit/modal.lua 统一「模态浮层」外壳（更多 / 地址管理 / 账号管理 / 书籍设置 等面板共用）。
local Safe = require("xread.core.err").scope("modal")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Geom = require("ui/geometry")
local InputContainer = require("ui/widget/container/inputcontainer")
local Blitbuffer = require("ffi/blitbuffer")
local Size = require("ui/size")
local UIManager = require("ui/uimanager")
local UICommon = require("xread.uikit.ui_common")
local Repaint = require("xread.uikit.repaint")
local OverlayBase = require("xread.uikit.overlay")
local Err = require("xread.core.err")
local M = {}
local live = nil
local function still_shown(d)
    if not d then return false end
    local ok, shown = Safe.safe(function() return UIManager:isWidgetShown(d) end)
    return ok and shown == true
end
function M.show(opts)
    opts = opts or {}
    local frame = opts.frame
    if not frame then return nil end
    local default_channel = not opts.channel or opts.channel == "modal"
    if default_channel then live = nil end
    local sw, sh = Device.screen:getWidth(), Device.screen:getHeight()
    local dimen = Geom:new{ w = sw, h = sh }
    local on_close = opts.on_close
    local dim_backdrop = opts.dim_backdrop ~= false
    -- 0.8.73：夜间墨水屏取消全屏压暗，改为无遮罩的面板矩形局部刷新，避免整屏泛白中间帧。
    if dim_backdrop and Repaint.night_modal_no_dim() then dim_backdrop = false end
    local rule_h = 0
    if opts.bottom_rule == true then
        local native = (Size and Size.border and Size.border.window) or Device.screen:scaleBySize(1.5)
        rule_h = math.max(1, math.floor((tonumber(native) or 1.5) + 0.5))
    end
    local d
    local closing = false
    local function request_close()
        if closing then return end
        closing = true
        if on_close then local ok_close, keep = Safe.safe(on_close); if ok_close and keep == false then closing = false; return end end
        if live == d then live = nil end
        local clean_mode = (d and d._xread_refresh_mode) or Repaint.panel_mode()
        local clean_region = d and d._xread_refresh_region or nil
        if still_shown(d) then
            d._xread_last_close_mode = clean_mode
            Err.safe("ui", "modal.close_fallback", nil,
                function() UIManager:close(d, clean_mode, clean_region) end)
        elseif not (d and d._xread_last_close_mode) then
            Err.safe("ui", "modal.close_repaint", nil,
                function() Repaint.setDirty("all", clean_mode, clean_region) end)
        end
        closing = false
    end
    local Overlay = InputContainer:extend{}
    local align = opts.align
    local edge_margin = tonumber(opts.margin) or Device.screen:scaleBySize(12)
    function Overlay:init()
        self.dimen = dimen
        if dim_backdrop then
            self.alpha = 0.5
        else
            self.alpha = nil
        end
        self.ges_events = {}
        if Device:hasKeys() then
            self.key_events = { Close = { { Device.input.group.Back } } }
        end
        if align ~= "top_right" then
            self[1] = CenterContainer:new{ dimen = dimen, frame }
        else
            self[1] = CenterContainer:new{ dimen = dimen, frame }
        end
    end
    function Overlay:onGesture(ges)
        if ges and ges.ges == "tap" then
            return self:onTap(nil, ges)
        end
        return false
    end
    function Overlay:onTap(_arg, ges)
        local pos = (ges and ges.pos) or (_arg and _arg.pos)
        if opts.fullscreen_blank_close == true or not pos then
            request_close()
            return true
        end
        local rect = d and d._xread_panel_rect
        if rect and rect.w > 0 and rect.h > 0 and rect:contains(pos) then
            return true
        end
        request_close()
        return true
    end
    function Overlay:onClose()
        request_close()
        return true
    end
    function Overlay:paintTo(bb, x, y)
        if dim_backdrop then UICommon.dimBackdrop(bb, x, y, self.dimen.w, self.dimen.h) end
        if align == "top" then
            local fsize = frame:getSize()
            local fw, fh = fsize.w, fsize.h
            local px = x + math.floor((self.dimen.w - fw) / 2)
            local py = y + edge_margin
            if px < x then px = x end
            if py < y then py = y end
            if fh > self.dimen.h - edge_margin then
                py = y
            end
            frame:paintTo(bb, px, py)
            local rule = self._xread_bottom_rule or 0
            if rule > 0 then
                bb:paintRect(px, math.floor(py + fh - rule), fw, rule, Blitbuffer.COLOR_BLACK)
            end
            return
        end
        if align == "top_right" then
            local fsize = frame:getSize()
            local fw, fh = fsize.w, fsize.h
            if fh + edge_margin * 2 <= self.dimen.h then
                local px = x + self.dimen.w - fw - edge_margin
                local py = y + edge_margin
                if px < x then px = x end
                if py < y then py = y end
                frame:paintTo(bb, px, py)
                local rule = self._xread_bottom_rule or 0
                if rule > 0 then
                    bb:paintRect(px, math.floor(py + fh - rule), fw, rule, Blitbuffer.COLOR_BLACK)
                end
                return
            end
        end
        self[1]:paintTo(bb, x, y)
    end
    d = Overlay:new{}
    d._xread_bottom_rule = rule_h
    d._xread_owned = true
    d._xread_modal_surface = true
    d._xread_home_occluder = opts.fullscreen_blank_close == true
    local panel_mode = opts.show_mode or Repaint.panel_mode()
    d._xread_refresh_mode = panel_mode
    do
        local ok_size, fsize = Safe.safe(function() return frame:getSize() end)
        local fw = ok_size and fsize and tonumber(fsize.w) or sw
        local fh = ok_size and fsize and tonumber(fsize.h) or math.floor(sh * 0.5)
        local px, py = math.floor((sw - fw) / 2), math.floor((sh - fh) / 2)
        if align == "top" then
            py = edge_margin
            if fh > sh - edge_margin then py = 0 end
        elseif align == "top_right" and fh + edge_margin * 2 <= sh then
            px = sw - fw - edge_margin
            py = edge_margin
        end
        if px < 0 then px = 0 end
        if py < 0 then py = 0 end
        -- 0.8.93：刷新区域外扩一圈（边框/圆角/阴影），避免关闭弹窗后边缘残留旧像素。
        local pad = Device.screen:scaleBySize(6)
        local rx = math.max(0, px - pad)
        local ry = math.max(0, py - pad)
        local rw = math.min(sw - rx, fw + pad * 2)
        local rh = math.min(sh - ry, fh + pad * 2)
        d._xread_panel_rect = Geom:new{ x = rx, y = ry, w = rw, h = rh }
        d.frame_dimen = d._xread_panel_rect
    end
    if default_channel then live = d end
    d._request_close = request_close   -- autotest / 兜底外部关闭用
    -- 0.8.93：新模态出现时撤销 DialogTransition 的 trailing restore，
    -- 避免「旧工具栏恢复、新面板上屏、并集再恢复」连续多次物理刷新（更多按钮连续闪烁）。
    Safe.safe(function() require("xread.uikit.dialog_transition").cancel_pending() end)
    OverlayBase.show(d, {
        channel = opts.channel or "modal",
        replace = opts.replace ~= false,
        dismiss_cards = true,
        baseline = opts.full_baseline == true,
        commit = false,
        show_mode = panel_mode,
        repaint_mode = panel_mode,
        show_dimen = (not dim_backdrop) and d._xread_panel_rect or nil,
    })
    return d
end
function M.isShown()
    local shown = still_shown(live)
    if not shown then live = nil end
    return shown
end
function M.current() return still_shown(live) and live or nil end
return M
