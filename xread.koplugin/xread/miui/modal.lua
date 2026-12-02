-- xread.koplugin/xread/miui/modal.lua
-- 统一「模态浮层」外壳（更多 / 地址管理 / 账号管理 / 书籍设置 等面板共用）。
--
-- 为什么收口：这些面板的内容（frame）各不相同，但「外壳」逐字重复——
--   InputContainer:extend + CenterContainer + dimBackdrop + 点空白/返回键关闭
--   + full 刷新 + 自己维护的 dialog 引用。散在 4 处，且各自为政：
--   不与卡片底座互斥、show 时机不统一，半透明遮罩叠在「未刷净的正文」上
--   就出现正文文字透出/错位的重影（用户截图：正文上盖「更多」面板，底下一层重影）。
--
-- 本工厂只做「外壳」这一层共性，业务零改动：
--   · 全局单实例：新浮层 show 前关掉在屏的旧浮层（跨 FM / ReaderUI 两个实例共享）；
--   · 与 dialog_card 全局注册表互斥：show 前关掉在屏卡片，堆里永远只留一层；
--   · show 前整屏基线刷一次：把底下正文刷成干净一帧，再叠半透明遮罩，杜绝重影；
--   · 关闭回调 on_close 由调用方传入，原有「保存草稿 / 清 SHARED 引用 / full 刷」
--     逻辑完全不动。
--
-- 关键：本工厂**不**自己关 dialog、不重复 full 刷——那些都在调用方的 on_close
-- 里（saveAndClose / closePanel），工厂只负责在它们之外补上「show 前基线刷」和互斥。
--
-- 用法：
--   local Modal = require("xread.miui.modal")
--   local dialog = Modal.show{
--       frame = frame,                 -- 居中卡片 widget（FrameContainer 等）
--       on_close = function() ... end, -- 点空白/返回键时调用（原有关闭逻辑照搬）
--   }
--   -- 调用方继续持有 dialog 引用，主动关闭照旧用 UIManager:close(dialog)；
--   -- 工厂通过 isWidgetShown 感知它已不在屏，不会误判为仍在屏。

local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local UIManager = require("ui/uimanager")
local UICommon = require("xread.ui_common")
local Repaint = require("xread.miui.repaint")

local M = {}

-- 当前在屏的浮层（模块级 = FM 与 ReaderUI 两个插件实例共享，避免各弹一层叠一起）
local live = nil

local function still_shown(d)
    if not d then return false end
    local ok, shown = pcall(function() return UIManager:isWidgetShown(d) end)
    return ok and shown == true
end

--- 显示一个模态浮层。
-- @param opts.frame     居中卡片 widget（必填）
-- @param opts.on_close  点空白/返回键时的业务回调（可选，原有关闭逻辑照搬）
-- @param opts.full_baseline show 前是否先整屏基线刷（默认 true；修重影的关键）
-- @return dialog 浮层实例（调用方持有，主动关闭仍用 UIManager:close(dialog)）
function M.show(opts)
    opts = opts or {}
    local frame = opts.frame
    if not frame then return nil end

    -- 单实例：先关掉在屏的旧浮层（只 close widget；旧的 on_close 语义由它自己的
    -- 关闭路径负责，这里不重复触发业务回调，避免 saveDraft 被调用两次）。
    -- 0.6.133：走 Repaint.close（自带 full），与下面 Repaint.commit() 同 tick 合并成 1 次。
    if still_shown(live) then
        pcall(function() Repaint.close(live) end)
    end
    live = nil
    -- 与卡片底座互斥：show 前关掉在屏的提示卡/进度卡（保留 sticky 卡）。
    pcall(function() require("xread.dialog_card").dismissAll(nil, true) end)

    local sw, sh = Device.screen:getWidth(), Device.screen:getHeight()
    local dimen = Geom:new{ w = sw, h = sh }
    local on_close = opts.on_close

    -- 必须用实例（:new）入窗：直接 show 类不会跑 init，
    -- _ordered_touch_zones 为 nil，任何手势广播都会 ipairs(nil) 崩溃。
    local Overlay = InputContainer:extend{}
    function Overlay:init()
        self.dimen = dimen
        self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = dimen } } }
        if Device:hasKeys() then
            self.key_events = { Close = { { Device.input.group.Back } } }
        end
        self[1] = CenterContainer:new{ dimen = dimen, frame }
    end
    function Overlay:onTap()
        if live == self then live = nil end
        if on_close then pcall(on_close) end
        return true
    end
    function Overlay:onClose()
        if live == self then live = nil end
        if on_close then pcall(on_close) end
        return true
    end
    function Overlay:paintTo(bb, x, y)
        UICommon.dimBackdrop(bb, x, y, self.dimen.w, self.dimen.h)
        self[1]:paintTo(bb, x, y)
    end

    local d = Overlay:new{}
    live = d

    -- 关键：show 前整屏基线刷一次，把底下正文/首页刷成干净一帧。
    -- 半透明遮罩（dimBackdrop 带 alpha）会透出底图；若底图此刻是 e-ink 局部
    -- 刷新残留的半更新像素，透出来的就是错位的重影字。整屏刷一次基线再叠遮罩，
    -- 重影消失。与 UIManager:show 在同一轮事件循环，KOReader 合并为一次物理刷。
    if opts.full_baseline ~= false then
        Repaint.commit()
    end
    UIManager:show(d)
    return d
end

--- 供调用方查询当前是否有本工厂的浮层在屏（感知外部 UIManager:close 后的失效引用）。
function M.isShown()
    local shown = still_shown(live)
    if not shown then live = nil end
    return shown
end

return M
