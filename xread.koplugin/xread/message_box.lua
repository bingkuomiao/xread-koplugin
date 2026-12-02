-- 统一提示 / 确认框（MessageBox）。
--
-- 渲染已收敛到唯一底座 xread/dialog_card.lua 的 Card（Dialog Kit 三槽位：
-- head 标题+右上✕ / body msg浓墨+note弱化 / actions 横线+等分按钮+竖线）。
-- 本模块只保留「提示/确认框」的生命周期语义：单实例、sticky 置顶不被后台顶掉、
-- timeout 自动关闭、confirm 的主/次按钮与回调、autotest box_geom 坐标。
-- 进度卡（ProgressToast）用的是同一个 Card，只是 show_close=false + 原地 setText。
--
-- 兼容：老调用只传 text / title / buttons 照常；新调用可传 msg/note 分层。
--   MessageBox.show{ text="…", title="…", timeout=4 }
--   MessageBox.show{ title="失败", msg="连接超时", note="（服务器无响应）", buttons={…} }
--   MessageBox.confirm{ text="…", ok_text="删除", callback=function(ok) … end }

local DialogCard = require("xread.dialog_card")
local UIManager = require("ui/uimanager")
local Repaint = require("xread.miui.repaint")
local logger = require("logger")
local _ = require("gettext")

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

    M.close()
    -- 全局单实例：新卡入栈前关掉其它仍显示的卡（保留必须用户处理的 sticky 卡），
    -- 避免提示卡和进度卡上下叠着。
    DialogCard.dismissAll(nil, true)

    -- 关键：渲染已委托给 dialog_card.Card，Card:close() 不知道本模块的 live。
    -- 把「清 live」挂到卡片的 on_close 上——按钮 / ✕ / 点外 / 返回键所有关闭
    -- 路径都必经 Card:close() → on_close，等价于重构前 Box:close() 里的
    -- `if live == self then live = nil end`，杜绝 sticky 卡关掉后 live 残留。
    local user_on_close = opts.on_close
    local ok, box = pcall(function()
        return DialogCard.Card:new{
            text = text,
            msg = msg,
            note = note,
            title = card_title,
            buttons = opts.buttons,
            status_line = opts.status_line,
            show_close = true,
            dismissable = opts.dismissable ~= false,
            full_refresh = opts.full_refresh == true,
            sticky = opts.sticky == true,
            on_close = function()
                if live == box then live = nil end
                if user_on_close then pcall(user_on_close) end
            end,
        }
    end)
    if not ok or not box then
        logger.warn("[MiuRead][MessageBox] create failed", tostring(box))
        -- 兜底：卡片建不起来时绝不能把话吞掉，用原生 InfoMessage 撑 30s。
        pcall(function()
            local InfoMessage = require("ui/widget/infomessage")
            UIManager:show(InfoMessage:new{ text = main_text, timeout = 30 })
        end)
        return nil
    end

    live = box
    UIManager:show(box)
    -- e-ink 基线刷（关键）：卡片叠在正文/首页上时，UIManager 默认只局部刷卡片
    -- 区域（ui 模式），不清底 → 正文旧像素透过卡片留白显示出来，就是「确认框
    -- 文字和正文叠在一起」的根因。show 后立即同步标记整屏 full，让「清底 +
    -- 画卡片」在同一次 flush 完成；后续不再重复刷，避免多次黑闪。
    Repaint.commit()
    -- autotest 几何：box_geom 每个按钮一行，用例 grep btn1=/btn2= 取坐标。
    box:reportGeometry("msgbox")
    -- sticky 卡片出现在首页时可能被排队的首页重绘盖住，补一次延迟整屏刷新。
    if box.sticky then Repaint.paint("msgbox", "full") end

    local timeout = tonumber(opts.timeout)
    if timeout and timeout > 0 then
        UIManager:scheduleIn(timeout, function()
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
    local ok, box = pcall(function()
        return DialogCard.Card:new{
            msg = text,
            -- 0.6.96 样式统一：横幅也走「标题左对齐 + 下方黑线」同款结构。
            title = _("操作提示"),
            show_close = false,
            dismissable = false,
            top_ratio = -0.24,   -- 负值 = 卡片中心下移，落在屏幕偏下
            on_close = function()
                if toast_live == box then toast_live = nil end
            end,
        }
    end)
    if not ok or not box then
        logger.warn("[MiuRead][MessageBox] toast create failed", tostring(box))
        return nil
    end
    toast_live = box
    UIManager:show(box)
    -- 与模态卡同理：toast 叠在正文上时也要先整屏清底，否则正文透字。
    Repaint.commit()
    local t = tonumber(timeout) or 2.2
    if t > 0 then
        UIManager:scheduleIn(t, function()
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
    pcall(function() box:close() end)
end

--- 关闭当前提示/确认框（合并刷新，避免闪烁）。
function M.close()
    local box = live
    if box then
        live = nil
        DialogCard.untrack(box)
        box._closed = true
        -- 0.6.132：close 直接带 full，同 tick 与随后 show 的 commit 合并成一次。
        pcall(function() Repaint.close(box) end)
    end
end

--- 统一确认框：主操作（确定/删除/修改）在左并加粗，忽略在右。
function M.confirm(opts)
    opts = opts or {}
    local cb = opts.callback
    local resolved = false
    local function finish(v)
        if resolved then return end
        resolved = true
        if cb then pcall(cb, v) end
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
                text = opts.ok_text or "确定", bold = true,
                callback = function() finish(true) end,
            },
            {
                text = opts.cancel_text or _("忽略"),
                callback = function() finish(false) end,
            },
        },
        on_close = function() finish(false) end,
    }
end

--- 卡片尺寸（兼容旧引用；唯一来源是 dialog_card.metrics）。
--- @return card_w, pad, border, top_ratio
function M.cardMetrics()
    local m = DialogCard.metrics()
    return m.card_w, m.pad, m.border, m.top_ratio
end

return M
