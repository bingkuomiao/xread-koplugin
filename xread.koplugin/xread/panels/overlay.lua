-- xread.koplugin/xread/panels/overlay.lua
--
-- 六套浮层（提示卡、进度卡、模态面板、更多面板、目录、快捷面板）渲染内容各不相同，
-- 但「上屏」这一步逐字重复：单实例替换、与卡片注册表互斥、show 前清底、show 后
-- Repaint.commit，以及关闭时的 Repaint.close/untrack。本模块只收口这一层生命周期，
-- 不接管任何业务渲染：
--   Overlay.show(widget, opts)  按 channel 单实例入栈，可选清卡片/清底/同帧提交
--   Overlay.close(widget, opts) 去注册、标记已关、走 Repaint.close 合并刷新
--   Overlay.close_channel(name) 关掉某个通道当前在屏的实例
--   Overlay.is_shown(widget)    感知外部 UIManager:close 后的失效引用
--
-- channel 之间相互独立：提示卡与进度卡不能互相顶掉，模态面板也不该被轻提示关掉。
-- 跨类型互斥（弹层出现前收掉在屏卡片）由 dismiss_cards 显式声明。
local Safe = require("xread.core.err").scope("overlay")
local UIManager = require("ui/uimanager")
local Repaint = require("xread.uikit.repaint")
local Err = require("xread.core.err")
local Geom = require("ui/geometry")
local M = {}
local live_by_channel = {}
local function still_shown(widget)
    if not widget then return false end
    local ok, shown = Safe.safe(function() return UIManager:isWidgetShown(widget) end)
    return ok and shown == true
end
--- 当前通道里仍在屏的实例；引用已失效时顺手清掉。
function M.live(channel)
    local widget = live_by_channel[channel]
    if widget and not still_shown(widget) then
        live_by_channel[channel] = nil
        return nil
    end
    return widget
end
--- 关闭一个弹层。默认先摘掉 dialog_card 注册表，避免关闭后 dismissAll 再关一次。
--- opts.repaint=false 时只 close widget，由调用方自己合并刷新（进度卡 on_close 用）。
function M.close(widget, opts)
    opts = opts or {}
    if not widget then return false end
    local channel = opts.channel
    if channel and live_by_channel[channel] == widget then
        live_by_channel[channel] = nil
    end
    if opts.untrack ~= false then
        Safe.safe(function() require("xread.panels.dialog_card").untrack(widget) end)
    end
    widget._closed = true
    local close_mode = widget._xread_refresh_mode or "ui"
    local close_region = widget._xread_refresh_region
    if opts.repaint == false then
        Safe.safe(function() UIManager:close(widget) end)
    else
        Safe.safe(function() Repaint.close(widget, close_mode, close_region) end)
    end
    -- 没把 widget 真正摘栈，_closed 已经置 true，后续按钮再走 close 会被直接 return。
    -- 这里统一查一次真实栈状态，仍在屏就强制摘掉，保证任何通道的弹层都能下屏。
    if still_shown(widget) then
        Err.safe("ui", "overlay.close_fallback", nil,
            function() UIManager:close(widget) end)
        Err.safe("ui", "overlay.close_repaint", nil,
            function() Repaint.setDirty("all", close_mode, close_region) end)
    end
    return true
end
function M.close_channel(channel, opts)
    local widget = live_by_channel[channel]
    live_by_channel[channel] = nil
    if not widget then return false end
    return M.close(widget, opts)
end
--- 入栈一个弹层。
--- @param widget table 已构建好的 widget / Card
--- @param opts table
---   channel       通道名（默认 "default"），同通道单实例
---   replace       是否先关同通道旧实例（默认 true）
---   dismiss_cards 是否在入栈前收掉在屏卡片（保留 sticky）
---   baseline      show 前是否整屏清底（默认 false；模态遮罩必须 true）
---   commit        show 后是否同帧 Repaint.commit（默认 true）
---   geometry      传给 widget:reportGeometry 的标签（可选）
---   paint_sticky  是否给 sticky 卡补一次延迟整屏刷
---   show_mode     传给 UIManager:show 的刷新模式（可选，工具栏用 "fast"）
---   repaint_mode  show 后整屏标脏的模式（可选，默认 "ui"；大面板传 "[partial]"）
---   show_dimen    传给 UIManager:show 的区域（可选，工具栏用 panel_dimen）
function M.show(widget, opts)
    opts = opts or {}
    local channel = opts.channel or "default"
    local old_region = nil
    if opts.replace ~= false then
        local old = live_by_channel[channel]
        old_region = old and old._xread_refresh_region or nil
        live_by_channel[channel] = nil
        -- 旧实例的业务 on_close 由它自己的关闭路径负责；这里只关 widget，
        -- 避免同一份「保存草稿 / 清引用」被执行两次。
        if old and still_shown(old) then
            Safe.safe(function() Repaint.close(old, old._xread_refresh_mode, old._xread_refresh_region) end)
        end
    end
    if opts.dismiss_cards then
        -- 关键：新 widget 在 Card:init 时已经进注册表，若这里不把它作为 keep，
        -- dismissAll 会立刻把它自己 close 掉（_closed=true）。随后仍然 show，
        -- 得到一张「已关闭」的卡：按钮/✕ 再调 close() 会被 _closed 直接 return，
        Safe.safe(function() require("xread.panels.dialog_card").dismissAll(widget, true) end)
    end
    -- 0.7.68：非整页弹层不再默认整屏 full（e-ink 每次 full 都是一次黑闪）：
    --   · baseline 仅显式要求时提交（整屏面板清底用）；
    --   · 其余情况解冻上一步 defer 关窗，由下面的 ui 刷新接手「关旧+画新」；
    --   · show 后默认只标脏（ui），不再 Repaint.commit() 全屏全刷。
    local resumed_deferred = false
    if opts.baseline then
        Repaint.commit()
    else
        Safe.safe(function() resumed_deferred = Repaint.resume_deferred() == true end)
    end
    live_by_channel[channel] = widget
    -- 否则 UIManager:show 后按钮/✕ 再走 Card:close() 会被 _closed 直接 return，
    -- 表现就是「刚弹出来就关不掉」。真正已关闭的旧卡不会走到这里（调用方会新建）。
    if widget._closed then
        widget._closed = false
        Err.safe("ui", "overlay.retrack", nil,
            function() require("xread.panels.dialog_card").track(widget) end)
    end
    if opts.show_mode == nil then opts.show_mode = opts.repaint_mode or "ui" end
    -- 卡片（MessageBox/ProgressToast）只画中间一块白卡，不带整屏遮罩：
    -- 没显式传区域时直接用卡片矩形，上屏/关窗都只刷新卡片那块，不整屏闪。
    local show_dimen = opts.show_dimen
    if show_dimen == nil and widget._card_rect then
        show_dimen = widget._card_rect
    end
    -- 记录本次上屏的区域：关闭时只恢复该区域（工具栏面板/小卡片），
    -- 不把一次局部弹层关掉变成整屏 ui 刷新。
    if show_dimen ~= nil then widget._xread_refresh_region = show_dimen end
    if opts.repaint_mode ~= nil then widget._xread_refresh_mode = opts.repaint_mode end
    -- UIManager:show 自己会 setDirty(widget, show_mode, show_dimen)；对 alpha 遮罩
    -- 还会把下层一起标脏（重画缓冲），因此不需要再额外 setDirty("all") 整屏刷一次。
    -- 旧实现固定 setDirty("all", repaint_mode or "ui")：会把工具栏 fast 首帧直接
    -- 升级成整屏 ui 刷新（点正文中部整屏一闪），也会让大面板同 tick 叠一次整屏。
    UIManager:show(widget, opts.show_mode, show_dimen)
    -- 0.7.80：如果刚从 defer 关闭解冻，旧面板的像素还留在缓冲/屏幕上；
    -- 这张卡只标了自身局部区域，必须整屏补一次脏，否则旧面板残影会留在四周。
    if resumed_deferred and show_dimen ~= nil then
        -- 0.7.90：defer 解冻后仍需补刷旧面板/新面板覆盖的足迹，但不再用整屏 full
        -- （那是切换更多/设置时的黑闪）。局部面板走旧∪新矩形 + 非闪模式；压暗全屏
        -- 面板 show_dimen 为 nil 不会走到这里。
        local restore = show_dimen
        if old_region then
            local x = math.min(old_region.x or 0, show_dimen.x or 0)
            local y = math.min(old_region.y or 0, show_dimen.y or 0)
            local right = math.max((old_region.x or 0) + (old_region.w or 0),
                (show_dimen.x or 0) + (show_dimen.w or 0))
            local bottom = math.max((old_region.y or 0) + (old_region.h or 0),
                (show_dimen.y or 0) + (show_dimen.h or 0))
            restore = Geom:new{ x = x, y = y, w = right - x, h = bottom - y }
        end
        Safe.safe(function() Repaint.setDirty("all", Repaint.transition_mode(), restore) end)
    end
    if opts.commit == true then
        Repaint.commit()
    end
    if opts.geometry and widget.reportGeometry then
        Safe.safe(function() widget:reportGeometry(opts.geometry) end)
    end
    if opts.paint_sticky and widget.sticky then
        -- 只补刷卡片自身区域（整屏 full 会把每次提示/确认弹窗变成一次黑闪）。
        local rect = widget._card_rect
        Repaint.paint("overlay." .. channel, "ui", rect)
    end
    return widget
end
function M.is_shown(widget)
    return still_shown(widget)
end
return M
