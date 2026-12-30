-- 长任务进度提示（整本缓存 / 整本导出 / 进度同步 / 更新安装）。
local Safe = require("xread.core.err").scope("progresstoast")
local Autotest = require("xread.core.autotest")
local DialogCard = require("xread.uikit.dialog_card")
local Overlay = require("xread.uikit.overlay")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local _ = require("gettext")
local ActivityStatus = require("xread.core.activity_status")
local Timer = require("xread.core.timer")
local function infer_activity(text, opts)
    if opts and opts.activity ~= nil then
        local a = tostring(opts.activity)
        return a ~= "" and a or nil
    end
    local s = tostring(text or "")
    if s:find("切换书源", 1, true) then return _("切换中") end
    if s:find("缓存", 1, true) then return _("缓存中") end
    if s:find("下载", 1, true) then return _("下载中") end
    if s:find("同步", 1, true) then return _("同步中") end
    if s:find("更新", 1, true) then return _("更新中") end
    if s:find("刷新", 1, true) then return _("刷新中") end
    return nil
end
local function infer_title(text, opts)
    if opts and opts.title ~= nil and opts.title ~= "" then
        return tostring(opts.title)
    end
    local s = tostring(text or "")
    if s:find("切换书源", 1, true) then return _("切换书源") end
    if s:find("缓存", 1, true) then return _("缓存书籍") end
    if s:find("下载", 1, true) then return _("下载书籍") end
    if s:find("同步", 1, true) then return _("同步进度") end
    if s:find("更新", 1, true) then return _("更新软件") end
    if s:find("刷新", 1, true) then return _("刷新数据") end
    return _("任务进度")
end
local M = {}
local live
local last_aborted = false
local last_confirmed = false
local MAIN_CO = coroutine.running()
local function yield_slice(delay)
    local co = coroutine.running()
    if not co or co == MAIN_CO then return end
    Timer.fire("toast", delay or .08, function()
        local ok, err = coroutine.resume(co)
        if not ok then logger.dbg("[XRead][ProgressToast] resume failed", tostring(err)) end
    end, Timer.app_scope())
    coroutine.yield()
end
M.yield_slice = yield_slice
function M.hint(text)
    return tostring(text or "")
end
function M.show(text, opts)
    opts = type(opts) == "table" and opts or {}
    if live and live.has_buttons and not opts.buttons and not opts.force then
        return live
    end
    M.close()
    local with_buttons = opts.buttons == true
    local ack_only = opts.ack == true and not with_buttons
    local wait_button = opts.wait_button == true
    local only_cancel = opts.only_cancel == true
    last_aborted, last_confirmed = false, false
    local toast = { aborted = false, confirmed = false, waiting = false,
        has_buttons = with_buttons, first_text = true, key = opts.key, on_close = opts.on_close }
    local card_ok, card = Safe.safe(function()
        local buttons
        if ack_only then
            buttons = { { text = _("知道了"), bold = true, immediate = true } }
        elseif with_buttons then
            buttons = {
                { text = "取消", bold = false, close_on_tap = false, callback = function() toast.aborted = true; last_aborted = true end },
            }
            if not only_cancel then
                buttons[#buttons + 1] = {
                    text = wait_button and "等待" or "确定",
                    bold = true,
                    close_on_tap = false,
                    callback = function()
                        toast.confirmed = true
                        last_confirmed = true
                        if wait_button then
                            toast.waiting = true
                            if Autotest.enabled() then
                                Autotest.log("progress_wait=1 task_kept=true")
                                Autotest.flush()
                            end
                            M.close()
                        else
                            if live and live.card then live.card:hideButtons() end
                        end
                    end,
                }
            end
        end
        return DialogCard.Card:new{
            title = infer_title(text, opts),
            msg = tostring(text or ""),
            show_close = false,
            dismissable = false,
            block_back = true,
            sticky = true,
            buttons = buttons,
            on_close = function()
                if live == toast then live = nil end
                if toast.activity then ActivityStatus.clear() end
            end,
        }
    end)
    if not card_ok or not card then
        logger.warn("[XRead][ProgressToast] create failed", tostring(card))
        return nil
    end
    toast.card = card
    live = toast
    local activity = infer_activity(text, opts)
    toast.activity = activity
    if activity then
        ActivityStatus.set(activity)
        yield_slice(0.01)
    end
    Overlay.show(card, {
        channel = "progress", replace = true, dismiss_cards = true,
        show_mode = card._xread_refresh_mode,
        repaint_mode = card._xread_refresh_mode,
    })
    if Autotest.enabled() then
        Autotest.logf("progress_card buttons=%s ack=%s only_cancel=%s wait_button=%s",
            tostring(with_buttons), tostring(ack_only), tostring(only_cancel), tostring(wait_button))
        if (with_buttons or ack_only) and (not only_cancel or ack_only) then
            Timer.fire("toast", 0.35, function()
                if card then card:reportGeometry("progress") end
            end, Timer.app_scope())
        end
        Autotest.flush()
    end
    return toast
end
function M.update(text, delay, force_paint)
    local toast = live
    if toast and toast.card and text ~= nil then
        Safe.safe(function() toast.card:setText(tostring(text), nil) end)
        if force_paint or toast.first_text then
            toast.first_text = false
            UIManager:forceRePaint()
            if Autotest.enabled() then Autotest.log("progress_force=1") end
        end
    end
    if Autotest.enabled() and text ~= nil then
        Autotest.logf("progress_update text=%s live=%s", tostring(text), tostring(toast ~= nil))
    end
    local aborted = last_aborted or (toast ~= nil and toast.aborted == true)
    yield_slice(delay)
    return not aborted
end
function M.aborted()
    return last_aborted or (live ~= nil and live.aborted == true)
end
function M.abort()
    last_aborted = true
    if live then live.aborted = true end
end
function M.confirmed()
    return last_confirmed or (live ~= nil and live.confirmed == true)
end
function M.close()
    local toast = live
    live = nil
    if not toast then return end
    if toast.activity then ActivityStatus.clear() end
    local card = toast.card
    if card then Safe.safe(function() card:close() end) end
    if type(toast.on_close) == "function" then Safe.safe(toast.on_close, "toast_close") end
end
function M.close_if(key)
    if key and live and live.key == key then
        M.close()
    end
end
function M.owned_by(key)
    return live ~= nil and live.key == key
end
function M.aborted_for(key)
    if key ~= nil and not M.owned_by(key) then return false end
    return M.aborted()
end
return M
