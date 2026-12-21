-- xread.koplugin/xread/uikit/modal.lua 统一「模态浮层」外壳（更多 / 地址管理 / 账号管理 / 书籍设置 等面板共用）。
-- 为什么收口：这些面板的内容（frame）各不相同，但「外壳」逐字重复—— InputContainer:extend + CenterContainer + dimBackdrop + 点外部/返回键关闭
-- + full 刷新 + 自己维护的 dialog 引用。散在 4 处，且各自为政： 不与卡片底座互斥、show 时机不统一，半透明遮罩叠在「未刷净的正文」上
-- 就出现正文文字透出/错位的重影（用户截图：正文上盖「更多」面板，底下一层重影）。  本工厂只做「外壳」这一层共性，业务零改动： · 全局单实例：新浮层 show 前关掉在屏的旧浮层（跨 FM / ReaderUI 两个实例共享）；
-- · 与 dialog_card 全局注册表互斥：show 前关掉在屏卡片，堆里永远只留一层； · show 前整屏基线刷一次：把底下正文刷成干净一帧，再叠半透明遮罩，杜绝重影；
-- · 关闭回调 on_close 由调用方传入，原有「保存草稿 / 清 SHARED 引用 / full 刷」 逻辑完全不动。  关键：本工厂**不**自己关 dialog、不重复 full 刷——那些都在调用方的 on_close
-- 里（saveAndClose / closePanel），工厂只负责在它们之外补上「show 前基线刷」和互斥。  用法： local Modal = require("xread.uikit.modal")
-- local dialog = Modal.show{ frame = frame,                 -- 居中卡片 widget（FrameContainer 等）
-- on_close = function() ... end, -- 点外部/返回键时调用（原有关闭逻辑照搬） } -- 调用方继续持有 dialog 引用，主动关闭照旧用 UIManager:close(dialog)；
-- -- 工厂通过 isWidgetShown 感知它已不在屏，不会误判为仍在屏。
local Safe = require("xread.core.err").scope("modal")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local UIManager = require("ui/uimanager")
local UICommon = require("xread.panels.ui_common")
local Repaint = require("xread.uikit.repaint")
local OverlayBase = require("xread.panels.overlay")
local Err = require("xread.core.err")
local M = {}
-- 当前在屏的浮层（模块级 = FM 与 ReaderUI 两个插件实例共享，避免各弹一层叠一起）
local live = nil
local function still_shown(d)
    if not d then return false end
    local ok, shown = Safe.safe(function() return UIManager:isWidgetShown(d) end)
    return ok and shown == true
end
--- 显示一个模态浮层。
-- @param opts.frame     居中卡片 widget（必填）
-- @param opts.on_close  点弹窗外区域/返回键时的业务回调（可选，原有关闭逻辑照搬）
-- @param opts.fullscreen_blank_close  仅整屏弹出页显式开启：点面板内空白也关闭（默认 false，面板内空白不关闭）
-- @param opts.full_baseline show 前是否先整屏基线刷（默认 true；修重影的关键）
-- @return dialog 浮层实例（调用方持有，主动关闭仍用 UIManager:close(dialog)）
function M.show(opts)
    opts = opts or {}
    local frame = opts.frame
    if not frame then return nil end
    -- 单实例：先关掉在屏的旧浮层（只 close widget；旧的 on_close 语义由它自己的
    -- 关闭路径负责，这里不重复触发业务回调，避免 saveDraft 被调用两次）。
    -- 单实例替换与卡片互斥由 Overlay 统一：同 channel 的旧浮层只 close，
    -- 不触发它的业务 on_close（避免 saveDraft 被调用两次）。
    live = nil
    local sw, sh = Device.screen:getWidth(), Device.screen:getHeight()
    local dimen = Geom:new{ w = sw, h = sh }
    local on_close = opts.on_close
    -- 0.7.90：贴边上/半屏白面板（更多等）可不压暗全屏：避免整屏遮罩重画造成
    -- 「先黑后白」。不压暗时只刷新面板自身矩形，面板外保持原页面不动。
    local dim_backdrop = opts.dim_backdrop ~= false
    local d
    local closing = false
    -- 旧实现只 pcall(on_close)，若调用方忘了 UIManager:close(dialog)，浮层会留在栈上，
    -- 表现为「点外面没反应、面板卡住」。这里先跑业务回调，再兜底查一次真实栈状态。
    local function request_close()
        if closing then return end
        closing = true
        if live == d then live = nil end
        if on_close then Safe.safe(on_close) end
        local clean_mode = (d and d._xread_refresh_mode) or Repaint.panel_mode()
        -- 0.7.90：不压暗的模式只恢复了面板自身矩形，关闭时也必须只刷该矩形；
        -- 压暗模式 region=nil 仍整屏恢复底图。
        local clean_region = d and d._xread_refresh_region or nil
        if still_shown(d) then
            d._xread_last_close_mode = clean_mode
            Err.safe("ui", "modal.close_fallback", nil,
                function() UIManager:close(d, clean_mode, clean_region) end)
        elseif not (d and d._xread_last_close_mode) then
            -- 业务关闭路径（Repaint.close(dialog)）已经带模式排过一次整屏刷新，
            -- 这里只给「被外部裸 close 摘栈」兜底，避免同一次关闭再补刷一遍。
            Err.safe("ui", "modal.close_repaint", nil,
                function() Repaint.setDirty("all", clean_mode, clean_region) end)
        end
        closing = false
    end
    -- 必须用实例（:new）入窗：直接 show 类不会跑 init，
    -- _ordered_touch_zones 为 nil，任何手势广播都会 ipairs(nil) 崩溃。
    local Overlay = InputContainer:extend{}
    -- 0.6.224：align="top" 时卡片顶部对齐、水平居中，供「更多」这类上半屏面板使用；
    -- 默认仍是居中（其余面板不改观感）。
    local align = opts.align
    local edge_margin = tonumber(opts.margin) or Device.screen:scaleBySize(12)
    function Overlay:init()
        self.dimen = dimen
        -- 根因：遮罩走 UICommon.dimBackdrop，是在**当前缓冲**上原地压暗（darkenRect），
        -- 不是往上覆盖一层新像素；而 UIManager:setDirty(dialog, "ui") 默认只把该 widget
        -- 自身标脏（uimanager.lua 里「普通 widget」那条分支），下面一层不会被重画 ——
        -- 同一片像素被第 2、3、N 次压暗，就成了用户截图里「连点测试，背景越来越黑」。
        -- KOReader 对这个场景有现成约定（uimanager.lua 注释原话「doing transparency right
        -- requires having an up to date background against which to blend」）：顶层 widget
        -- 的 alpha 落在 (0,1) 之间时，setDirty 会把它下面的 widget 一并标脏，底层先按原样
        -- 重画、再叠一次遮罩，于是幂等。这个 0.5 不参与任何绘制计算，只是给 UIManager 的标记。
        if dim_backdrop then
            self.alpha = 0.5
        else
            self.alpha = nil
        end
        -- 0.7.93：不要用 ges_events.Tap + onTap（会通过 handleEvent 广播给所有子控件的 onTap，
        -- 子行按钮会先吃掉面板内空白/面板外点击）；改由 onGesture 直接分发，子控件仍按自身范围优先。
        self.ges_events = {}
        if Device:hasKeys() then
            self.key_events = { Close = { { Device.input.group.Back } } }
        end
        if align ~= "top_right" then
            self[1] = CenterContainer:new{ dimen = dimen, frame }
        else
            -- 仍然建一个居中容器做度量容器；paintTo 里再决定贴右上还是退回居中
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
        -- 0.7.92：插件内弹出页统一关闭规则——只有「点关闭按钮」或「点弹窗外部区域」
        -- 才关闭；点面板内部空白只吞掉，不关闭。整屏弹出页（如阅读记录）是例外，
        -- 由调用方显式传 fullscreen_blank_close=true（目前仅 ReadingStats 自建全屏页在
        -- 自己的 onTap 处理空白关闭）。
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
            -- 面板高度应小于屏高；极端情况下兜底裁到屏内，避免底部按钮点不到。
            if fh > self.dimen.h - edge_margin then
                py = y
            end
            frame:paintTo(bb, px, py)
            return
        end
        if align == "top_right" then
            local fsize = frame:getSize()
            local fw, fh = fsize.w, fsize.h
            -- 卡片太高（贴顶会溢出屏幕底部）时退回居中，避免长菜单被裁掉
            if fh + edge_margin * 2 <= self.dimen.h then
                local px = x + self.dimen.w - fw - edge_margin
                local py = y + edge_margin
                if px < x then px = x end
                if py < y then py = y end
                frame:paintTo(bb, px, py)
                return
            end
        end
        self[1]:paintTo(bb, x, y)
    end
    d = Overlay:new{}
    d._xread_owned = true
    -- 0.7.70：记录本次大面板的清底刷新模式，Repaint.close/关闭回调会沿用，
    -- 也供 Overlay.close 的兜底标脏保持一致。
    local panel_mode = opts.show_mode or Repaint.panel_mode()
    d._xread_refresh_mode = panel_mode
    -- 0.7.71：记录面板 frame 在屏上的区域，供「检测中…/版本号回填」这类
    -- 面板内文字更新只刷面板区域（不整屏 ui 连闪）。按 Overlay:paintTo 的
    -- 定位规则（顶部贴边 / 右上 / 居中）算出真实屏幕矩形。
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
        d._xread_panel_rect = Geom:new{ x = px, y = py, w = fw, h = fh }
    end
    live = d
    d._request_close = request_close   -- autotest / 兜底外部关闭用
    -- 关键：show 前整屏基线刷一次，把底下正文/首页刷成干净一帧。
    -- 半透明遮罩（dimBackdrop 带 alpha）会透出底图；若底图此刻是 e-ink 局部
    -- 刷新残留的半更新像素，透出来的就是错位的重影字。整屏刷一次基线再叠遮罩，
    -- 重影消失。与 UIManager:show 在同一轮事件循环，KOReader 合并为一次物理刷。
    -- 关键：show 前整屏基线刷一次，把底下正文/首页刷成干净一帧。
    -- 半透明遮罩会透出底图；若底图是 e-ink 局部刷新残留，透出来就是错位重影。
    -- baseline 由 Overlay 在 show 前执行，commit=false 让 UIManager:show 自己标脏。
    -- 0.7.68：默认不再 show 前整屏 baseline full（那正是「点按钮先闪黑屏」的来源）；
    -- 真需要整屏清底时显式传 full_baseline=true。show 用 ui 波形，遮罩 alpha=0.5
    -- 会让 KOReader 连底层一起重画，不会透字。
    OverlayBase.show(d, {
        channel = "modal",
        replace = true,
        dismiss_cards = true,
        baseline = opts.full_baseline == true,
        commit = false,
        -- 0.7.70：PW3 等 REAGL 墨水屏改用 "[partial]"（驱动升成区域全清）避免
        -- GC16_FAST 在原生正文上留下旧黑字透出；非墨水屏仍为 ui。
        show_mode = panel_mode,
        repaint_mode = panel_mode,
        -- 0.7.90：不压暗面板只标脏面板矩形，整屏不参与刷新。
        show_dimen = (not dim_backdrop) and d._xread_panel_rect or nil,
    })
    return d
end
--- 供调用方查询当前是否有本工厂的浮层在屏（感知外部 UIManager:close 后的失效引用）。
function M.isShown()
    local shown = still_shown(live)
    if not shown then live = nil end
    return shown
end
return M
