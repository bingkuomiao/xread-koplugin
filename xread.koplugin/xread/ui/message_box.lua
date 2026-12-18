-- 统一提示 / 确认框（MessageBox）。
--
-- 渲染已收敛到唯一底座 xread/ui/dialog_card.lua 的 Card（Dialog Kit 三槽位：
-- head 标题+右上✕ / body msg浓墨+note弱化 / actions 横线+等分按钮+竖线）。
-- 本模块只保留「提示/确认框」的生命周期语义：单实例、sticky 置顶不被后台顶掉、
-- timeout 自动关闭、confirm 的主/次按钮与回调、autotest box_geom 坐标。
-- 进度卡（ProgressToast）用的是同一个 Card，只是 show_close=false + 原地 setText。
--
-- 兼容：老调用只传 text / title / buttons 照常；新调用可传 msg/note 分层。
--   MessageBox.show{ text="…", title="…", timeout=4 }
--   MessageBox.show{ title="失败", msg="连接超时", note="（服务器无响应）", buttons={…} }
--   MessageBox.confirm{ text="…", ok_text="删除", callback=function(ok) … end }

local Safe = require("xread.core.err").scope("messagebox")
local DialogCard = require("xread.ui.dialog_card")
local Overlay = require("xread.ui.overlay")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local _ = require("gettext")
local Timer = require("xread.core.timer")

local M = {}
local live = nil
-- 轻量 toast（自动消失的结果反馈）单独一条通道：它与模态卡 live 语义不同，
-- 两者可以同时存在（toast 不顶掉正在操作的模态卡，模态卡也不该被 toast 冲掉）。
-- 但 toast 自身全局单实例：新 toast 到达先收掉旧 toast，避免多条轻提示叠在一起。
local toast_live = nil

--- 提示/确认框：基于统一 Card，套上「单实例 + sticky + timeout」语义。
function M.show(opts)
    opts = opts or {}
    local text = tostring(opts.text or "")
    local msg = opts.msg and tostring(opts.msg) or nil
    local note = opts.note and tostring(opts.note) or nil
    local main_text = (msg and msg ~= "") and msg or text
    if main_text == "" and not (opts.title and opts.title ~= "") then return nil end
    -- 0.6.96 样式统一：每张卡都要有标题（图3：标题左对齐 + 下方黑线）。
    -- 未传 title 的 confirm / show 调用统一补四字默认标题，覆盖所有路径。
    local card_title = opts.title
    if not card_title or card_title == "" then card_title = _("操作提示") end
    -- 后端不可达这类卡片必须等用户处理，后台失败提示不能把它冲掉。
    -- 只有「仍真正在屏幕上」的 sticky 卡才挡后续弹窗：卡片关闭后 live 若因
    -- 任何路径残留，isWidgetShown 为 false，不能让它把之后的 confirm 全吞掉
    -- （v0.6.45-test 曾因此「检查更新/下载点了没反应」）。
    if live and live.sticky and UIManager:isWidgetShown(live) then return nil end

    -- 关键：渲染已委托给 dialog_card.Card，Card:close() 不知道本模块的 live。
    -- 把「清 live」挂到卡片的 on_close 上——按钮 / ✕ / 点外 / 返回键所有关闭
    -- 路径都必经 Card:close() → on_close，等价于重构前 Box:close() 里的
    -- `if live == self then live = nil end`，杜绝 sticky 卡关掉后 live 残留。
    local user_on_close = opts.on_close
    local ok, box = Safe.safe(function()
        return DialogCard.Card:new{
            text = text,
            msg = msg,
            note = note,
            left_align = opts.left_align == true,
            title = card_title,
            buttons = opts.buttons,
            status_line = opts.status_line,
            show_close = true,
            dismissable = opts.dismissable ~= false,
            full_refresh = opts.full_refresh == true,
            sticky = opts.sticky == true,
            on_close = function()
                if live == box then live = nil end
                if user_on_close then Safe.safe(user_on_close) end
            end,
        }
    end)
    if not ok or not box then
        logger.warn("[XRead][MessageBox] create failed", tostring(box))
        -- 兜底：卡片建不起来时绝不能把话吞掉，用原生 InfoMessage 撑 30s。
        Safe.safe(function()
            local InfoMessage = require("ui/widget/infomessage")
            UIManager:show(InfoMessage:new{ text = main_text, timeout = 30 })
        end)
        return nil
    end

    live = box
    -- 单实例 + 与卡片注册表互斥 + 清底 + 同帧提交统一走 Overlay；
    -- geometry 仍按 msgbox 输出，供 18_more_panel/35_modal_darken 取按钮坐标。
    Overlay.show(box, {
        channel = "message",
        replace = true,
        dismiss_cards = true,
        geometry = "msgbox",
        paint_sticky = true,
    })

    local timeout = tonumber(opts.timeout)
    if timeout and timeout > 0 then
        Timer.fire("message_box", timeout, function()
            if live == box then box:close() end
        end)
    end
    return box
end

--- 统一轻量提示（toast）：操作完成的结果反馈，自动消失、不打断阅读。
--- 与 show（模态卡）的区别：
---   · toast 不设「知道了」按钮、不抢焦点、timeout 后自行收起；
---   · toast 用负 top_ratio 把卡片下移到屏幕偏下，避开正文中心；
---   · toast 仍走同一个 Card 底座（同一套视觉），仍进全局注册表（受 dismissAll 管理），
---     但新 toast 只收掉旧 toast，不顶掉正在显示的模态卡 / 进度卡。
--- timeout 默认 2.2s；传 0 表示常驻（极少用）。
function M.toast(text, timeout)
    text = tostring(text or "")
    if text == "" then return nil end
    M.closeToast()
    local ok, box = Safe.safe(function()
        return DialogCard.Card:new{
            msg = text,
            -- 0.6.96 样式统一：横幅也走「标题左对齐 + 下方黑线」同款结构。
            title = _("操作提示"),
            show_close = false,
            dismissable = false,
            top_ratio = -0.24,   -- 负值 = 卡片中心下移，落在屏幕偏下
            -- 0.6.153：横幅底部加「知道了」区域（与模态卡同款按钮行）。
            -- 点这一行立即收起；原来的 timeout 自动消失照旧保留。
            -- 不传 callback：由 Card 的按钮包装统一走 self:close()，
            -- on_close 里清 toast_live，避免「先关一次再关一次」的双重关闭。
            buttons = {
                { text = _("知道了"), bold = true },
            },
            on_close = function()
                if toast_live == box then toast_live = nil end
            end,
        }
    end)
    if not ok or not box then
        logger.warn("[XRead][MessageBox] toast create failed", tostring(box))
        return nil
    end
    toast_live = box
    -- toast 独占 channel，不顶掉正在操作的模态卡；仍需 show 后同帧清底。
    Overlay.show(box, { channel = "toast", replace = true })
    local t = tonumber(timeout) or 2.2
    if t > 0 then
        Timer.fire("message_box", t, function()
            if toast_live == box then M.closeToast() end
        end)
    end
    return box
end

--- 只关掉当前 toast（不动模态卡）。单实例由 toast_live 保证。
function M.closeToast()
    local box = toast_live
    if not box then return end
    toast_live = nil
    Overlay.close(box, { channel = "toast" })
end

--- 关闭当前提示/确认框（合并刷新，避免闪烁）。
function M.close()
    local box = live
    if box then
        live = nil
        -- 0.6.132：close 直接带 full，同 tick 与随后 show 的 commit 合并成一次。
        Overlay.close(box, { channel = "message" })
    end
end

--- 统一确认框：忽略在左、主操作（确定/删除/修改）在右并加粗。
--- 0.6.229：所有确认框统一「忽略在左、功能按钮在右」，与系统弹窗的取消优先一致。
function M.confirm(opts)
    opts = opts or {}
    local cb = opts.callback
    local resolved = false
    local function finish(v)
        if resolved then return end
        resolved = true
        if cb then Safe.safe(cb, v) end
    end
    return M.show{
        title = opts.title,
        text = opts.text or "",
        msg = opts.msg,
        note = opts.note,
        timeout = nil,
        -- 0.6.98：普通确认框点「弹窗外」=取消（用户要求：取消走 ✕ 或弹窗外）；
        -- sticky 卡（连不上服务器等必须处理的）仍不可点外取消。
        -- 点「弹窗内」的非按钮区域一律无反应，由 Card:onTap 的坐标判断兜底。
        dismissable = opts.sticky ~= true,
        full_refresh = opts.full_refresh == true,
        sticky = opts.sticky == true,
        buttons = {
            {
                text = opts.cancel_text or _("忽略"),
                callback = function() finish(false) end,
            },
            {
                text = opts.ok_text or "确定", bold = true,
                callback = function() finish(true) end,
            },
        },
        on_close = function()
            finish(false)
            -- 0.6.179：调用方自己的 on_close 必须转发。
            -- 原来这里只 finish，opts.on_close 被静默丢弃，于是调用方挂在
            -- on_close 上的「解除防重入」永远不执行（长按删除点忽略后无法再弹窗）。
            if opts.on_close then Safe.safe(opts.on_close) end
        end,
    }
end

--- 卡片尺寸（兼容旧引用；唯一来源是 dialog_card.metrics）。
--- @return card_w, pad, border, top_ratio
function M.cardMetrics()
    local m = DialogCard.metrics()
    return m.card_w, m.pad, m.border, m.top_ratio
end

return M
