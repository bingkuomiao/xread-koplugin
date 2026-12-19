-- 长任务进度提示（整本缓存 / 整本导出 / 进度同步 / 更新安装）。
--
-- 渲染已收敛到唯一底座 xread/ui/dialog_card.lua 的 Card（与提示/确认框同一套
-- Dialog Kit 三槽位：白底 2px 黑边圆角卡片 + 按钮栏横线/竖线）。
-- 与提示框的区别只有两点：show_close=false（过程态，无 ✕）、文字用 setText
-- 原地刷新（不重建 widget，进度数字每轮更新也不闪）。
--
-- 本模块只保留进度卡的生命周期语义：
--   · 单实例，文字原地刷新；
--   · 「取消」→ aborted=true（调用方据此中止子进程）；
--   · 「等待/确定」→ confirmed=true：「等待」收起卡片但任务继续，「确定」收起按钮行；
--   · update() 让出一次时间片（UIManager 借机处理点击/重绘），返回 false 表示已取消；
--   · autotest：progress_card / progress_card_wait_hit / progress_wait 锚点全部保留。
--
-- 用法：
--   ProgressToast.show("正在下载 0%（0/21）", { buttons=true, wait_button=true })
--   go_on = ProgressToast.update("正在下载 38%（8/21）", 0.08)  -- false=已取消
--   ProgressToast.aborted() / confirmed() / close()

local Safe = require("xread.core.err").scope("progresstoast")
local Autotest = require("xread.core.autotest")
local DialogCard = require("xread.ui.dialog_card")
local Overlay = require("xread.ui.overlay")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local _ = require("gettext")
-- 操作状态通道：进度卡出现/刷新/关闭时同步两处顶部状态栏的同步图标文字，
-- 这样过程态无需依赖弹窗也能被看见（见 xread/core/activity_status.lua）。
local ActivityStatus = require("xread.core.activity_status")
local Repaint = require("xread.xreadui.repaint")
local Timer = require("xread.core.timer")

-- 从进度文字推断简短操作标签：优先用调用方显式给的 opts.activity，
-- 否则按「正在下载/正在缓存/正在同步/正在更新/正在切换…」归一成「×中」。
local function infer_activity(text, opts)
    if opts and opts.activity ~= nil then
        local a = tostring(opts.activity)
        return a ~= "" and a or nil
    end
    -- 按关键字优先级匹配（长词在前，避免「更新包」被拆成「更新」）。
    -- 不做字节级截取：Lua 模式按字节处理，切中文会出乱码，直接用固定短标签。
    local s = tostring(text or "")
    if s:find("切换书源", 1, true) then return _("切换中") end
    if s:find("缓存", 1, true) then return _("缓存中") end
    if s:find("下载", 1, true) then return _("下载中") end
    if s:find("同步", 1, true) then return _("同步中") end
    if s:find("更新", 1, true) then return _("更新中") end
    if s:find("刷新", 1, true) then return _("刷新中") end
    return nil
end

-- 进度卡的标题（head 槽位）：与其它弹窗一样，每张进度卡都要有语义标题 +
-- 标题下黑线。调用方可显式传 opts.title；否则按进度文字推断出与确认框同款
-- 的四字标题（下载书籍 / 缓存书籍 / 同步进度 / …），保证缓存、下载这类长任务
-- 的二次弹窗也有标题区域。没有可识别关键词时用兜底标题。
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
-- 上一次卡片的状态标志：即使卡片已 close（如点了「等待」），状态仍可读。
local last_aborted = false
local last_confirmed = false

-- 模块加载时所在的主协程：用它区分「任务协程」与「主/测试线程」。
-- 只有任务协程里才允许 yield；主线程上 coroutine.yield 会抛错。
local MAIN_CO = coroutine.running()

-- 让出一次时间片：UIManager 借这段时间处理点击/重绘，超时后再唤醒协程。
-- 用户点了「等待」后卡片已被关掉，轮询协程仍必须 yield，否则 while 变忙等。
local function yield_slice(delay)
    local co = coroutine.running()
    if not co or co == MAIN_CO then return end
    Timer.fire("toast", delay or .08, function()
        local ok, err = coroutine.resume(co)
        if not ok then logger.dbg("[XRead][ProgressToast] resume failed", tostring(err)) end
    end)
    coroutine.yield()
end

-- 兼容旧调用点：按钮文字已直接写明「取消 / 等待」，不再追加提示语。
function M.hint(text)
    return tostring(text or "")
end

--- opts.buttons=true 显示「取消 / 确定（等待）」；短任务（同步）无按钮。
function M.show(text, opts)
    opts = type(opts) == "table" and opts or {}
    -- 后台任务（无按钮的进度刷新）不要顶掉用户正在点的那张「取消 / 等待」卡：
    -- 旧卡片被 close+重建后按钮回调全换新，用户刚点的位置落空，看起来像
    -- 「点了没反应」。带按钮的卡只在带按钮（或 force）的调用里才被替换。
    if live and live.has_buttons and not opts.buttons and not opts.force then
        return live
    end
    M.close()
    -- 单实例/卡片互斥/同帧清底由 Overlay 统一处理（保留 sticky 卡）。
    local with_buttons = opts.buttons == true
    local ack_only = opts.ack == true and not with_buttons
    local wait_button = opts.wait_button == true
    local only_cancel = opts.only_cancel == true

    last_aborted, last_confirmed = false, false
    local toast = { aborted = false, confirmed = false, waiting = false,
        has_buttons = with_buttons, first_text = true, key = opts.key }
    local card_ok, card = Safe.safe(function()
        local buttons
        if ack_only then
            -- 同步这类无法取消的后台任务：底部只留「知道了」，
            -- 外观与操作提示卡一致；点击只收起进度卡，任务继续跑完。
            buttons = { { text = _("知道了"), bold = true } }
        elseif with_buttons then
            buttons = {
                {
                    text = "取消",
                    bold = false,
                    callback = function() toast.aborted = true; last_aborted = true end,
                },
            }
            if not only_cancel then
                buttons[#buttons + 1] = {
                    text = wait_button and "等待" or "确定",
                    bold = true,
                    -- 「确定」= 收起按钮行、卡片变矮、任务继续（hideButtons 只重建内容）；
                    -- 「等待」= 回调内部自己 M.close()。两者都不能让 Card 按钮包装
                    -- 再无条件 self:close()：否则「确定」会把整卡关掉、进度不再可见。
                    -- 故固定为 false，关闭完全交给各自回调控制。
                    close_on_tap = false,
                    callback = function()
                        toast.confirmed = true
                        last_confirmed = true
                        if wait_button then
                            -- 「等待」= 收起进度卡，后台任务照常跑完
                            toast.waiting = true
                            if Autotest.enabled() then
                                Autotest.log("progress_wait=1 task_kept=true")
                                Autotest.flush()
                            end
                            M.close()
                        else
                            -- 「确定」= 收起按钮行，卡片变矮，任务继续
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
            -- 0.7.68：进度卡不可点外关闭（也不可被返回键收起）：只有「取消 / 等待」
            -- 能收卡，避免卡片被点掉后任务还在后台跑、用户又能再点下载起第二个导出。
            dismissable = false,
            block_back = true,
            -- sticky：其它弹层（确认框/面板）show 时 dismiss_cards 会保留 sticky 卡，
            -- 下载/同步进行中不会被误关掉（旧实现卡被关但后台任务照跑，像"进度消失"）。
            sticky = true,
            buttons = buttons,
            on_close = function()
                -- 与 message_box 同一模式：所有关闭路径（取消按钮 / ✕ / 返回键 /
                -- 卡片外点击）都必经 Card:close → on_close，在这里清 live，
                -- 避免 live 残留一个已关闭的带按钮卡、被 has_buttons 防护一直
                -- 挡住后续进度刷新。中止判定不受影响：aborted 已存到 last_aborted。
                if live == toast then live = nil end
                -- 任何关闭路径都把同步图标恢复为连接状态（与 M.close 双保险）。
                if toast.activity then ActivityStatus.clear() end
                -- 0.7.68：不再在关闭后再补一次 Repaint.after() 整屏 full——卡关一次
                -- 只应刷一次（旧实现 Repaint.close 一次 + 这里一次 = 闪两下）；
                -- 关闭本身已由 Card:close → Repaint.close 的 ui 刷新完成。
            end,
        }
    end)
    if not card_ok or not card then
        logger.warn("[XRead][ProgressToast] create failed", tostring(card))
        return nil
    end
    toast.card = card
    live = toast
    -- 顶部同步图标切到操作状态（更新中/下载中/…）；无有效标签时保持原连接状态。
    local activity = infer_activity(text, opts)
    toast.activity = activity
    if activity then
        ActivityStatus.set(activity)
        -- 关键：随后的业务多为同步阻塞网络请求，UI 主循环被占用。ActivityStatus.set
        -- 只标记脏区、不立即重绘，若不主动让出一帧，状态栏要等到任务结束（状态已被
        -- clear）才会画，用户永远看不到「×中」。yield_slice 在任务协程里交还一次
        -- 主循环让状态栏先画出来；主线程/测试直调时它会自动跳过。
        yield_slice(0.01)
    end
    -- 与提示卡同理：进度卡叠在正文上时 show 后先整屏清底，否则正文透字
    -- （截图确认框透字，进度卡是同一底座，同样会中招）。Overlay 负责这一步。
    Overlay.show(card, {
        channel = "progress", replace = true, dismiss_cards = true,
        show_mode = card._xread_refresh_mode,
        repaint_mode = card._xread_refresh_mode,
    })

    if Autotest.enabled() then
        Autotest.logf("progress_card buttons=%s ack=%s only_cancel=%s wait_button=%s",
            tostring(with_buttons), tostring(ack_only), tostring(only_cancel), tostring(wait_button))
        -- 卡片自身按 box_geom 输出按钮坐标；这里补进度卡专用的「等待」命中点。
        -- 必须等首帧画完再报：按钮 widget 的 dimen 那时才是屏幕绝对坐标
        -- （画之前只有手算值，进度卡内容行数和提示卡不同，会偏一整行）。
        if (with_buttons or ack_only) and (not only_cancel or ack_only) then
            Timer.fire("toast", 0.35, function()
                if card then card:reportGeometry("progress") end
            end)
        end
        Autotest.flush()
    end
    return toast
end

--- 更新文字并让出一次时间片；返回 false 表示用户点了「取消」。
--- force_paint=true：setText 后立即上屏，再进入可能阻塞的网络请求。
--- 同步每本书的 saveBookProgress 是 UI 线程阻塞调用；如果只标脏不强制刷，
--- 第一本请求可能一直占着主循环，屏幕会停在 show 时的「0/54」。
function M.update(text, delay, force_paint)
    local toast = live
    if toast and toast.card and text ~= nil then
        Safe.safe(function() toast.card:setText(tostring(text), nil) end)
        -- UI 线程阻塞的 saveBookProgress / 子进程收尾；只标脏会让屏幕停在
        -- show 时的「0/…」，看起来数字一直不动。后续帧由调用方按需传 force。
        if force_paint or toast.first_text then
            toast.first_text = false
            UIManager:forceRePaint()
            if Autotest.enabled() then Autotest.log("progress_force=1") end
        end
    end
    if Autotest.enabled() and text ~= nil then
        Autotest.logf("progress_update text=%s live=%s", tostring(text), tostring(toast ~= nil))
    end
    local aborted = toast ~= nil and toast.aborted == true
    -- 即使 live=nil（用户点了「等待」收起卡片），也要让出时间片。
    yield_slice(delay)
    return not aborted
end

function M.aborted()
    return last_aborted or (live ~= nil and live.aborted == true)
end

--- 外部取消入口：用于非按钮场景（菜单关闭、切书、页面退出）请求中止。
--- 只置状态，不直接 close；调用方的 update() 会在下一轮返回 false 并走 finally。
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
    -- 仅当关闭的是设置过状态的那张卡时，才把同步图标恢复为连接状态。
    if toast.activity then ActivityStatus.clear() end
    local card = toast.card
    if card then Safe.safe(function() card:close() end) end
    -- 0.7.68：去掉尾部 Repaint.after()（与 Card:close 的刷新重复，是关窗连闪两下的来源）。
end

--- 只关闭指定 key 的进度卡。用于短任务（切章）的收尾，避免新开的
--- 下载/缓存进度卡被上一个切章定时器误关。
function M.close_if(key)
    if key and live and live.key == key then
        M.close()
    end
end

return M
