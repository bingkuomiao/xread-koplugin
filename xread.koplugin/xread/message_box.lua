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

--- 提示/确认框：基于统一 Card，套上「单实例 + sticky + timeout」语义。
function M.show(opts)
    opts = opts or {}
    local text = tostring(opts.text or "")
    local msg = opts.msg and tostring(opts.msg) or nil
    local note = opts.note and tostring(opts.note) or nil
    local main_text = (msg and msg ~= "") and msg or text
    if main_text == "" and not (opts.title and opts.title ~= "") then return nil end
    -- 后端不可达这类卡片必须等用户处理，后台失败提示不能把它冲掉
    if live and live.sticky then return nil end

    M.close()

    local ok, box = pcall(function()
        return DialogCard.Card:new{
            text = text,
            msg = msg,
            note = note,
            title = opts.title,
            buttons = opts.buttons,
            show_close = true,
            dismissable = opts.dismissable ~= false,
            full_refresh = opts.full_refresh == true,
            on_close = opts.on_close,
            sticky = opts.sticky == true,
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
    -- autotest 几何：box_geom 每个按钮一行，用例 grep btn1=/btn2= 取坐标。
    box:reportGeometry("msgbox")
    -- sticky 卡片出现在首页时可能被排队的首页重绘盖住，补一次整屏刷新。
    if box.sticky then Repaint.paint("msgbox", "full") end

    local timeout = tonumber(opts.timeout)
    if timeout and timeout > 0 then
        UIManager:scheduleIn(timeout, function()
            if live == box then box:close() end
        end)
    end
    return box
end

--- 关闭当前提示/确认框（合并刷新，避免闪烁）。
function M.close()
    local box = live
    if box then
        live = nil
        box._closed = true
        pcall(function() UIManager:close(box) end)
        Repaint.paint("msgbox", "ui")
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
        dismissable = false,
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
