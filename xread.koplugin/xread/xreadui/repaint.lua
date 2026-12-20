-- xread.koplugin/xread/xreadui/repaint.lua 刷新 / 延迟任务的合并器。  背景：e-ink 上一次 "full" 刷新是真实的物理全刷（PW3 约 300~500ms 黑白闪），
-- 比 CPU 开销贵得多。插件里有一批「操作结束后稍等一会儿，再补一次全刷清残影」 的逻辑（首页切节后的 quality cleanup、目录重建、弹层关闭等）。
-- 用户快速连点几次时，这些延迟任务会各自排一个定时器，等时间到了连续触发 好几次全刷 —— 于是「点得快一点就黑闪好几下」。  这个模块做三件事：
-- 1. debounce(key, delay, fn)：同 key 的延迟任务只保留最后一个（覆盖式）。 2. paint(key, mode, rect, window)：同 key 的标脏请求在时间窗口内合并成一次，
-- full 优先于 ui，区域取并集。用于 dialog_transition / message_box 这类 「同一交互里连着标脏好几次」的路径。
-- 3. full_later(key, delay, target)：延迟全刷，天然去抖。  不做 setDirty 的同步降级：KOReader 的 setDirty 只是标记 dirty，同一轮事件
-- 循环里的多次标记本来就会合并成一次物理刷新；把 full 降成 ui 会留残影。 本模块合并的是「跨 tick、但同属一次交互」的重复请求，那是 KOReader 帮不了的。 
-- 所有合并动作都记在 M.stats 里；设置 XREAD_PERF_LOG=1 会在每次合并/冲刷后打 一行 logger.dbg，方便在真机上确认门限是否真的生效（WSL 上测不出 e-ink 耗时）。
local UIManager = require("ui/uimanager")
local Timer = require("xread.core.timer")
local logger = require("logger")
local Geom = require("ui/geometry")
local Geometry = require("xread.xreadui.modal_geometry")
local Err = require("xread.core.err")
local guard = Err.scope("repaint", "repaint.guard").safe
local function probe(fn, ...) return Err.probe("repaint", "repaint.probe", fn, ...) end
local M = {}
local _timers = {}
local _paints = {}
-- （Lua 的 local 只对声明之后的代码可见，写成函数定义之后再声明就成了另一个空表）。
-- 语义：active 期间 UIManager._repaint 直接 return（缓冲不画、屏不刷）；
--       gen 是代次，只有最后一代有权解除；defer_gen 记录「等待下一个人接手」的那一代。
local _freeze = { gen = 0, active = false, orig_repaint = nil, defer_gen = nil }
-- 0.7.20（P2）：真正上屏之后的回调。
-- KOReader 的上屏出口只有 UIManager:_repaint，Screen:refresh 发生在它末尾；
-- 从 _repaint 返回就代表这一帧已经交给屏幕 —— setDirty 只是标记脏区，不是上屏。
-- 冻结期间 _repaint 被短路（缓冲没画、屏没刷），那一帧不算上屏，所以不触发回调。
-- 回调一次性：注册后下一帧上屏完就清空，不做常驻挂钩，避免每帧都过一遍 Lua 表。
local _after_paint = {}
local _after_paint_hooked = false
local function installAfterPaintHook()
    if _after_paint_hooked then return end
    local orig = UIManager._repaint
    if type(orig) ~= "function" then return end
    _after_paint_hooked = true
    -- 一次性：回调跑完立刻把自己摘掉，把 _repaint 还原成原函数。
    -- 常驻替换上屏出口会和 suspend_render/resume_render 的保存-还原互相覆盖
    -- （冻结保存的是我这一层，恢复时又可能把我这层整体换掉），
    -- 实测会让「换章 + 目录跳章」用例出现状态被提前释放。摘掉最省心。
    local wrapper
    local function unhook()
        if UIManager._repaint == wrapper then UIManager._repaint = orig end
        _after_paint_hooked = false
    end
    wrapper = function(...)
        local frozen = _freeze.active
        orig(...)
        if frozen or #_after_paint == 0 then return end
        local cbs = _after_paint
        _after_paint = {}
        unhook()
        for i = 1, #cbs do guard(cbs[i]) end
    end
    UIManager._repaint = wrapper
end
--- 注册一次性「这一帧上屏完成后」回调；冻结期内的刷新不算上屏，不触发。
function M.on_after_paint(cb)
    if type(cb) ~= "function" then return end
    installAfterPaintHook()
    if not _after_paint_hooked then return end
    _after_paint[#_after_paint + 1] = cb
end
--- 累计计数，诊断/自动验收用。
M.stats = {
    full_requests = 0,
    full_issued = 0,
    full_merged = 0,
    paint_requests = 0,
    paint_issued = 0,
    paint_merged = 0,
    debounce_calls = 0,
    debounce_cancelled = 0,
    debounce_runs = 0,
    full_commit = 0,    -- A 类立即刷次数
    full_after = 0,     -- B 类合并后实际刷次数
}
local function perf(fmt, ...)
    if os.getenv("XREAD_PERF_LOG") ~= "1" then return end
    -- LuaJIT 不允许在嵌套闭包里直接用 ...，先在里面格式化好再送 logger
    local ok, msg = guard(string.format, fmt, ...)
    if not ok then return end
    probe(function() logger.dbg("[XRead][Perf] " .. msg) end)
end
-- full 在 SDL 上是一次整窗重画：WSLg/桌面下会白闪，鼠标指针在那几帧里看不见指到哪
-- 只在「整屏」语义上降级；局部区域请求本来就是 ui/partial。
local _full_mode_cache
function M.full_mode()
    if _full_mode_cache then return _full_mode_cache end
    local forced = os.getenv("XREAD_REPAINT_MODE")
    if forced == "full" or forced == "ui" or forced == "partial" or forced == "fast" then
        _full_mode_cache = forced
        probe(function() logger.info("[XRead][Repaint] force=" .. forced) end)
        return _full_mode_cache
    end
    _full_mode_cache = "full"
    guard(function()
        local Device = require("device")
        if Device and Device.hasEinkScreen and not Device:hasEinkScreen() then
            _full_mode_cache = "ui"
        end
    end)
    return _full_mode_cache
end
--- 0.7.70：大块白色模态面板（设置/更多/信息卡）的刷新模式。
--- PW3 等 REAGL 墨水屏上，GC16_FAST 局部刷新在「大片白底覆盖旧正文」时擦不干净，
--- 真机会看到旧正文黑字从弹窗里透出来（IMG_4271）。改用 KOReader 内部的
--- "[partial]"（no-merge partial）：Kindle 驱动会把 REAGL 局部更新升成
--- UPDATE_MODE_FULL，整块区域清底而无整屏黑闪；非墨水屏/LCD 仍用 ui。
function M.panel_mode()
    local forced = os.getenv("XREAD_REPAINT_MODE")
    if forced == "ui" or forced == "full" then return forced end
    local ok, eink = guard(function()
        local Device = require("device")
        return Device and Device.hasEinkScreen and Device:hasEinkScreen() == true
    end)
    if ok and eink then return "[partial]" end
    return "ui"
end
--- 0.7.92：目录页刷新模式。
--- 白天用 "[partial]"（PW3 REAGL，整块清底但不触发 GC16 全刷反相）；
--- 夜间 PW3 的 "[partial]" 会落到 GL16_INV 的 PARTIAL 更新，整页切换时容易
--- 留下旧正文/半屏残影，目录这种全屏大切换改用 full 让驱动一次清干净。
--- 非墨水屏返回 ui（模拟器/桌面不整窗重画）。
function M.catalog_mode()
    local ok, mode = guard(function()
        local Device = require("device")
        if not (Device and Device.hasEinkScreen and Device:hasEinkScreen() == true) then
            return "ui"
        end
        local screen = Device.screen
        if screen and screen.night_mode then return "full" end
        return "[partial]"
    end)
    return ok and mode or "ui"
end
--- 0.7.92：墨水屏上停用 UIManager 的 partial→full 自动晋升，以及「章节边界
--- 全刷」：PW3 的 full 是 GC16 物理反相闪屏，正文跨章后的下一页、目录第二页
--- 会突然黑一帧再恢复。显式手动「刷新」仍走 full，不受影响。
function M.disable_auto_full_refresh()
    local ok, eink = guard(function()
        local Device = require("device")
        return Device and Device.hasEinkScreen and Device:hasEinkScreen() == true
    end)
    if not (ok and eink) then return end
    guard(function() UIManager.FULL_REFRESH_COUNT = 0 end)
    guard(function() UIManager.refresh_count = 0 end)
    guard(function()
        if G_reader_settings then
            G_reader_settings:saveSetting("refresh_on_chapter_boundaries", false)
        end
    end)
    guard(function()
        if type(UIManager.ToggleNightMode) == "function" and not UIManager._xread_quiet_toggle then
            local orig = UIManager.ToggleNightMode
            UIManager.ToggleNightMode = function(self, ...)
                local r = orig(self, ...)
                self.FULL_REFRESH_COUNT = 0
                return r
            end
            UIManager._xread_quiet_toggle = true
        end
    end)
    guard(function()
        if type(UIManager.setRefreshRate) == "function" and not UIManager._xread_quiet_rate then
            local orig = UIManager.setRefreshRate
            UIManager.setRefreshRate = function(self, ...)
                local r = orig(self, ...)
                self.FULL_REFRESH_COUNT = 0
                return r
            end
            UIManager._xread_quiet_rate = true
        end
    end)
end
--- 0.7.90：整页切换（开书 / 回首页 / 换文档 settle）专用的非闪整屏模式。
--- 真机 Kindle 上 "full" 是 GC16 + UPDATE_MODE_FULL 的物理黑白反相闪：
--- 首页进正文、正文回首页都会先闪一帧全屏反色（IMG_4350 / IMG_4373），
--- 夜间模式下则表现为先白后黑。这里改用 "[partial]"：
---   · day：Kindle 驱动走 REAGL(partial) 整屏局部波形，不产生 GC16 全刷反相；
---   · night：驱动把 partial 映射到 GL16_INV（night_is_reagl=false 时 update_mode 仍为 PARTIAL），
---     同样不触发 GC16 full 反相；
---   · "[partial]" 不参与 UIManager 的 partial→full 计数晋升，不会第 N 次切换又随机闪黑；
---   · 非墨水屏模拟器仍用 ui（与 full_mode 的降级口径一致）。
function M.transition_mode()
    local forced = os.getenv("XREAD_REPAINT_MODE")
    if forced == "full" or forced == "ui" or forced == "partial" or forced == "[partial]" or forced == "fast" then
        return forced
    end
    local ok, eink = guard(function()
        local Device = require("device")
        return Device and Device.hasEinkScreen and Device:hasEinkScreen() == true
    end)
    if ok and eink then return "[partial]" end
    return "ui"
end
-- 以前 8 处业务代码直接写 UIManager:setDirty(x, "full")，绕过了 full_mode()：
-- 在模拟器/LCD 上仍按 e-ink 语义整窗重画（白闪、指针消失），而首页那批已经
-- 走 full_mode() 的地方不会。这里收成一个入口，业务侧只允许调本函数。
-- 兼容两种 KOReader 形态：
--   · mode 是字符串："full" 先过 full_mode()；
--   · mode 是函数（区域回调）：包一层，回调返回的 "full" 也过 full_mode()。
-- 不做合并/延迟——合并语义仍归 M.paint / M.full_later，这里只负责模式归一。
function M.setDirty(target, mode, region)
    if type(mode) == "function" then
        local raw = mode
        mode = function()
            local m, r = raw()
            if m == "full" then m = M.full_mode() end
            return m, r
        end
    elseif mode == "full" then
        mode = M.full_mode()
    end
    UIManager:setDirty(target, mode, region)
end
-- 回首页时 ReaderUI 关闭 → KOReader 会新起一个 FileManager 实例并 show(fast)；
-- 在 SDL 上 fast 仍是一次整窗重画（日志 Enqueued full），就是回首页那一下白闪、
-- 鼠标指针看不见。e-ink 上 fast 是 A2 局部波形，必须保留，所以只改非 e-ink。
do
    local ok = guard(function()
        local Device = require("device")
        if not (Device and Device.hasEinkScreen and not Device:hasEinkScreen()) then return end
        if type(UIManager.setDirty) ~= "function" or UIManager._xread_fast_downgraded then return end
        local orig = UIManager.setDirty
        UIManager.setDirty = function(self, target, refreshtype, region, dithering)
            if refreshtype == "fast" then refreshtype = "ui" end
            return orig(self, target, refreshtype, region, dithering)
        end
        UIManager._xread_fast_downgraded = true
    end)
end
local function now()
    local ok, socket = probe(require, "socket")
    if ok and socket and socket.gettime then
        return socket.gettime()
    end
    return os.time()
end
--- 同 key 覆盖式延迟执行。窗口期内再次调用会撤销上一次，只跑最后一次。
-- @param key string 逻辑任务名，例如 "home.rebuild"
-- @param delay number 秒
-- @param fn function 到点执行
function M.debounce(key, delay, fn)
    key = tostring(key or "")
    if key == "" or type(fn) ~= "function" then return end
    M.stats.debounce_calls = M.stats.debounce_calls + 1
    local previous = _timers[key]
    if previous then
        Timer.cancel("repaint.db." .. key)
        previous.cancelled = true
        M.stats.debounce_cancelled = M.stats.debounce_cancelled + 1
        perf("debounce cancel key=%s", key)
    end
    local entry = { scheduled_at = now() }
    entry.fn = function()
        if _timers[key] ~= entry then return end
        _timers[key] = nil
        if entry.cancelled then return end
        M.stats.debounce_runs = M.stats.debounce_runs + 1
        local ok, err = guard(fn)
        if not ok then
            guard(function()
                logger.warn("[XRead][Repaint] task failed", key, tostring(err))
            end)
        end
    end
    _timers[key] = entry
    Timer.after("repaint.db." .. key, delay or 0, entry.fn)
end
--- 把同一交互里对同一 key 的多次标脏合并成一次。
-- mode 取 "full" > "ui"；rect 取并集；window 默认 0.12s。
-- 首次请求在窗口末尾统一发出，所以不会比原来更早刷，也不会吞掉后续内容变化。
-- @param key string 交互标识，例如 "dialog.restore" / "msgbox"
-- @param mode string "ui" | "full"
-- @param rect table|nil nil 表示整屏
-- @param window number|nil 合并窗口（秒）
local _PAINT_RANK = { ui = 1, partial = 2, ["[partial]"] = 3, full = 4 }
local function paint_rank(mode)
    return _PAINT_RANK[mode] or 1
end
function M.paint(key, mode, rect, window)
    key = tostring(key or "")
    if key == "" then return end
    if type(mode) ~= "string" or not _PAINT_RANK[mode] then mode = "ui" end
    M.stats.paint_requests = M.stats.paint_requests + 1
    if mode == "full" then M.stats.full_requests = M.stats.full_requests + 1 end
    local pending = _paints[key]
    if not pending then
        pending = { mode = mode, rect = rect, flush_at = now(), merged = 0 }
        _paints[key] = pending
        pending.timer = function()
            if _paints[key] ~= pending then return end
            _paints[key] = nil
            M.stats.paint_issued = M.stats.paint_issued + 1
            if pending.mode == "full" then M.stats.full_issued = M.stats.full_issued + 1 end
            perf("paint flush key=%s mode=%s waited=%.3f merged=%d",
                key, pending.mode, now() - pending.flush_at, pending.merged)
            guard(function()
                local m = pending.mode
                if m == "full" then m = M.full_mode() end
                UIManager:setDirty("all", m,
                    pending.rect and Geom:new(pending.rect) or nil)
            end)
        end
        Timer.after("repaint.paint." .. key, window or 0.12, pending.timer)
        return
    end
    if paint_rank(mode) > paint_rank(pending.mode) then
        pending.mode = mode
    end
    pending.rect = Geometry.union(pending.rect, rect)
    pending.merged = pending.merged + 1
    M.stats.paint_merged = M.stats.paint_merged + 1
    if mode == "full" then M.stats.full_merged = M.stats.full_merged + 1 end
    perf("paint merge key=%s mode=%s rect=%s", key, mode,
        pending.rect and string.format("%dx%d+%d+%d", pending.rect.w, pending.rect.h,
            pending.rect.x, pending.rect.y) or "all")
end
--- 延迟一次全屏刷新（同 key 覆盖）。
-- target 用 "all" 表示整屏；传 widget 时只标记该 widget。
function M.full_later(key, delay, target)
    M.debounce(key, delay, function()
        M.setDirty(target or "all", "full")
    end)
end
----------------------------------------------------------------------
--
-- 背景：一次「关闭浮层 → 紧接着 show 新卡」在 KPW3 上是两次物理全刷（各
-- 300~500ms 黑闪）：关闭侧为清残影刷一次，show 侧为清底防透字又刷一次。
-- 全插件散着 20+ 处裸 setDirty("all","full")，KOReader 只能合并同一 tick 的，
-- 跨 tick 的合并不了。这里给两类 full 一个统一出口：
--
--   · M.commit()  —— A 类「必须立即生效」：show 前清底 / 全局反色 / 热重载兜底。
--                     立即刷，并取消由 M.after() 挂起的补刷（新界面已顺带清底）。
--   · M.after(key) —— B 类「操作结束后补刷残影」：关闭浮层/面板后。
--                     延迟一小段合并；期间若来了 M.commit() 或新的 after(同 key)，
--                     这次就撤销——避免「关 A→开 B」刷两次。
--
----------------------------------------------------------------------
local SURFACE_KEY = "surface.after"
local surface_gen = 0   -- 代次：commit 后递增，使挂起的 after 回调自动失效
--- defer 关闭时最多等多久让「下一个人」接手。取值权衡：
---   · 太短（<0.1s）：nextTick 里排的动作还没跑到就自己解冻了，白等；
---   · 太长（>0.4s）：动作确实不刷屏时（如纯后台检查更新），旧面板会多留一会儿。
--- 0.25s 覆盖 nextTick、一次 0.05s 轮询、以及 Modal 重建卡片这类同步开销。
local DEFER_WINDOW = 0.25
--- A 类：立即整屏 full 刷（清底/反色）。撤销挂起的 B 类补刷，避免紧接着又黑闪。
function M.commit()
    surface_gen = surface_gen + 1
    M.cancel(SURFACE_KEY)
    -- 这里就是那个「接手的人」：解除冻结时的一次整屏 full 同时覆盖「关掉旧面板」和
    if _freeze.defer_gen then
        local g = _freeze.defer_gen
        _freeze.defer_gen = nil
        if M.resume_render(g) then
            M.stats.full_commit = M.stats.full_commit + 1
            M.stats.full_defer_merged = (M.stats.full_defer_merged or 0) + 1
            perf("commit merged with deferred close")
            return
        end
    end
    UIManager:setDirty("all", M.full_mode())
    M.stats.full_commit = M.stats.full_commit + 1
end
--- B 类：关闭浮层/面板后补刷残影，延迟合并。
-- 期间若有 M.commit()（新界面 show 已清底）或再次 after()，本次撤销。
function M.after(delay)
    local gen = surface_gen
    M.debounce(SURFACE_KEY, delay or 0.12, function()
        if gen ~= surface_gen then return end   -- 已被 commit 或更新的 after 取代
        UIManager:setDirty("all", M.full_mode())
        M.stats.full_after = M.stats.full_after + 1
    end)
end
--
-- 依据 KOReader v2026.07.1 的 uimanager.lua：
--   UIManager:close(w) 不传 refreshtype 时会调用 _refresh(nil)，而 _refresh
--   在 mode==nil 时直接 return（源码注释：drop it to avoid enqueuing a useless
--   full-screen refresh），一个刷新都不排队；但 close 又对下层 widget 调了
--   setDirty，使 _repaint 的 dirty=true。于是 _repaint 末尾的兜底分支触发：
--       "no refresh got enqueued. Will do a partial full screen refresh"
--       -> _refresh("partial") 整屏
--   e-ink 的 partial 不清旧墨，被关掉的目录 / 面板（尤其细线条按钮）就以灰影
--   留在正文上，直到下一次 full 才消失 —— 即「返回时目录没消失就看到后面正文」。
--
-- 原来各关闭点用 close() + Repaint.after()（0.12s 后才补 full）。模拟器实测波形：
--   close(rt=nil) -> fallback partial(1072x1448) -> 0.118s 后 full
-- 多出一帧过渡图，且多一次物理刷新。
--
-- 这里把 "full" 直接作为 refreshtype 传给 close：_repaint 时队列已有 full，
-- 兜底分支不再触发，第一次物理刷新就是整屏 full，退出即干净。
-- 同时递增 surface_gen 并撤销挂起的 after，避免 0.12s 后再多刷一次 full。
-- 「关 A -> 立刻开 B」时 B 的 Modal.show/Repaint.commit 也在同一 tick 排 full，
-- KOReader 的 _refresh 会对相交区域做合并（full 优先），仍是 1 次全刷。
function M.close(widget, mode, region)
    if not widget then return end
    surface_gen = surface_gen + 1
    M.cancel(SURFACE_KEY)
    --
    -- ~52ms（实测），真机上就是连闪两下黑。同一 tick 内的关启 KOReader 自己会合并，
    -- 跨 tick 的合并不了，只能把「关」这一侧的刷推迟到「开」那一侧。
    --
    -- 做法：冻结上屏（_repaint 直接 return，缓冲与屏幕都不动，旧面板先留在屏上），
    -- 下一个人调 M.commit()（Modal.show / MessageBox / 进度卡 / 设置页都会调）时
    -- 解除冻结并做唯一一次整屏 full。窗口期内没有任何人接手，就由 watchdog 到点
    -- 自己解冻 —— 仍然是 1 次 full，只是晚 DEFER_WINDOW 秒。
    --
    -- 只给「明确有后续动作的关闭」用：纯关闭/退出必须立刻整屏清干净，不能留 0.2s
    -- 的旧画面（用户这时会去点屏幕上已经不存在的按钮）。
    if mode == "defer" then
        local gen = M.suspend_render(DEFER_WINDOW)
        if gen then
            _freeze.defer_gen = gen
            widget._xread_last_close_mode = "defer"
            UIManager:close(widget)
            M.stats.full_close_defer = (M.stats.full_close_defer or 0) + 1
            perf("close defer gen=%s", tostring(gen))
            return
        end
        mode = nil   -- 冻结不可用（拿不到 _repaint）：退回普通整屏 full
    end
    -- 0.7.68：默认关闭不再整屏 full（e-ink 每次 full 都是 300~500ms 黑闪）；
    -- 关闭弹层/面板改用 ui 波形一次性重画，仅显式传 "full" 时才整屏全刷。
    -- 0.7.70：大面板在墨水屏上默认用 "[partial]" 清底（见 panel_mode）；调用方未显式
    -- 传 mode 时跟随 widget 上屏时记录的刷新模式，避免只清上屏、关窗仍走 ui。
    if not mode then mode = widget._xread_refresh_mode end
    local requested_full = (mode == "full")
    if requested_full then mode = M.full_mode() end
    local close_mode = mode or "ui"
    if region == nil then region = widget._xread_refresh_region end
    widget._xread_last_close_mode = close_mode
    UIManager:close(widget, close_mode, region)
    if close_mode == "full" then
        M.stats.full_close = (M.stats.full_close or 0) + 1
    end
    perf("close mode=%s region=%s", tostring(close_mode),
        region and "region" or "fullscreen")
end
----------------------------------------------------------------------
--
-- 用途：换文档（switchDocument）期间让屏幕保持旧正文，避免「闪首页 / 闪白屏」。
-- 但该方法只在较新版本的 KOReader 里才有（v2026.07.1 完全没有），pcall 把
-- 「调用不存在的方法」静默吞掉后 owned_freeze 恒为 false —— 冻结与随后的
-- settle 全刷在这些设备上是彻头彻尾的死代码。
--
-- 这里改成自带实现：KOReader 的上屏出口只有 UIManager:_repaint()，_refresh()
-- 只负责把刷新请求排进 _refresh_stack，真正的 Screen:refresh 发生在 _repaint
-- 末尾。因此冻结期间只要让 _repaint 直接 return，屏幕就完全不动；队列里的
-- 请求在恢复时一律丢弃（区域已过期），换一次整屏 full 画完整的新正文。
--
-- 代次（gen）语义与 repaint 里其它延迟任务一致：连点换章时只有最后一次切换
-- 有权解除冻结，避免前一次的回调解掉后一次的冻结。watchdog 兜底防永久冻结。
-- （状态表 _freeze 声明在文件顶部，commit/close 也要读它。）
--- 冻结上屏。返回本次冻结的代次，nil 表示无法冻结（调用方应放弃削弱保护）。
-- @param timeout number|nil watchdog 秒数，默认 6s
function M.suspend_render(timeout)
    if not _freeze.active then
        local orig = UIManager._repaint
        if type(orig) ~= "function" then
            -- 拿不到上屏出口就干脆不冻结：半冻结比不冻结更难排查
            return nil
        end
        _freeze.orig_repaint = orig
        UIManager._repaint = function(self, ...)
            if _freeze.active then return end
            return orig(self, ...)
        end
        _freeze.active = true
    end
    _freeze.gen = _freeze.gen + 1
    local gen = _freeze.gen
    Timer.after("repaint.freeze." .. tostring(gen), timeout or 6, function()
        if _freeze.active and _freeze.gen == gen then
            guard(function() M.resume_render(gen) end)
        end
    end)
    perf("suspend_render gen=%d", gen)
    return gen
end
--- 解除冻结。
-- @param gen number|nil 传入则只允许「自己那一代」解除；nil 表示无条件解除
-- @return boolean 是否真的解除了
function M.resume_render(gen)
    if not _freeze.active then return false end
    if gen and _freeze.gen ~= gen then return false end
    _freeze.active = false
    -- 无论是「下一个人接手」还是「watchdog 到点」，等待标记都作废，
    -- 否则后面每次 commit 都会去试一次已经无效的代次。
    _freeze.defer_gen = nil
    if _freeze.orig_repaint then
        UIManager._repaint = _freeze.orig_repaint
    end
    -- 丢弃冻结期间积压的刷新请求：它们指向的区域/内容都已过期，
    -- 恢复后统一整屏重画一次，避免先闪一堆旧区域再补全。
    guard(function() UIManager._refresh_stack = {} end)
    -- 0.7.90：首帧/返回首页整屏用非闪切换模式，不再用物理全刷 GC16（真机黑屏反相来源）。
    local mode = M.transition_mode()
    M.setDirty("all", mode)
    perf("resume_render gen=%s mode=%s", tostring(gen), tostring(mode))
    return true
end
--- 0.7.68：解除「关旧 → 开新」的 defer 冻结，但不在这里排整屏 full。
--- 调用方（Overlay.show / Modal.show）随后用 ui 波形一次性画新界面，
--- 避免旧路径为了接手 defer 又黑闪一次。
function M.resume_deferred()
    local g = _freeze.defer_gen
    if not g then return false end
    _freeze.defer_gen = nil
    if not (_freeze.active and _freeze.gen == g) then return false end
    _freeze.active = false
    if _freeze.orig_repaint then UIManager._repaint = _freeze.orig_repaint end
    guard(function() UIManager._refresh_stack = {} end)
    perf("resume_deferred gen=%s", tostring(g))
    return true
end
--- 诊断/验收用：当前是否处于冻结状态。
function M.is_render_suspended()
    return _freeze.active == true
end
----------------------------------------------------------------------
--
-- 整屏 full」兜底。但冻结真正生效以后，这两次补刷在快设备上是纯浪费：
-- 实测 resume 帧、0.35s 帧、1.1s 帧三者 MD5 完全相同 —— 每换一章白白多黑闪两次。
--
-- 这里改成「先比对缓冲再决定刷不刷」：对 Screen.bb 做固定网格采样指纹（默认
-- 24×32 ≈ 768 像素，FFI 开销可忽略），只有画面相对上次检查点确实变了才补整屏
-- full，并把检查点推进到当前帧。慢设备上 crengine 迟到的重绘仍会被这次补刷清掉，
-- 快设备上则一次都不补。
local _watch = {}
--- 当前缓冲的稀疏指纹；拿不到缓冲时返回 nil（调用方退回保守行为）。
-- 直接按字节抽样 Screen.bb 的像素内存：不走 getPixel（返回的是 Color 结构体，
-- 换算颜色在多套 BB 实现下不一致，且 768 次类型转换比直接读内存慢一个量级）。
-- 第二个返回值是「为什么拿不到」的原因，供 XREAD_DIAG 诊断用（正常路径忽略）。
function M.screen_fingerprint()
    local ok, res, why = guard(function()
        local Screen = require("device").screen
        if not Screen or not Screen.bb then return nil, "no screen.bb" end
        local bb = Screen.bb
        -- bb 是 ffi 结构体，w/h 是 uint32、stride 是 size_t（cdata）；
        -- 直接参与 math.floor 会报「number expected」，一律先 tonumber 成 Lua 数字。
        local w  = tonumber(bb.w)
        local bh = tonumber(bb.h)
        local stride = tonumber(bb.stride)
        if not (w and bh and stride and w > 0 and bh > 0 and stride > 0) then
            return nil, "bad dims"
        end
        if bb.data == nil then return nil, "no bb.data" end
        local ffi = require("ffi")
        local p = ffi.cast("const uint8_t*", bb.data)
        local total = stride * bh
        local slots = 24 * 32
        local step = math.floor(total / slots)
        if step < 1 then step = 1 end
        local acc = 0
        local idx = 0
        for _ = 1, slots do
            idx = idx + step
            if idx >= total then break end
            acc = (acc * 33 + p[idx] + p[idx + 1]) % 4294967291
        end
        return acc, nil
    end)
    if not ok then return nil, tostring(res) end
    return res, why
end
--- 画面确实变化时才补一次整屏非闪重绘（0.7.90 起走 transition_mode，不再整屏 full 黑闪）。
-- @param key string 逻辑任务名（同 key 覆盖）
-- @param delay number 秒
-- @param baseline number|nil 检查点；传 nil 表示沿用上次的检查点
function M.full_if_changed(key, delay, baseline)
    key = tostring(key or "")
    if key == "" then return end
    local st
    if type(baseline) == "table" then
        -- 共享检查点：多个 settle 拍（0.35s / 1.1s）看同一份 base，
        -- 前一次补刷后推进 base，后一拍画面没再变就不再重复 full。
        st = baseline
        _watch[key] = st
    else
        st = _watch[key]
        if not st or baseline ~= nil then
            st = { base = baseline, skipped = 0, fired = 0 }
            _watch[key] = st
        end
    end
    M.debounce(key, delay, function()
        if _watch[key] ~= st then return end
        local h = M.screen_fingerprint()
        if h == nil or st.base == nil then
            -- 指纹不可用：保持旧行为（宁可多刷一次也不留残影）
            if h ~= nil then st.base = h end
            M.setDirty("all", M.transition_mode())
            st.fired = st.fired + 1
            return
        end
        if h ~= st.base then
            st.base = h
            st.fired = st.fired + 1
            M.setDirty("all", M.transition_mode())
            perf("settle fire key=%s", key)
        else
            st.skipped = st.skipped + 1
            perf("settle skip key=%s (no pixel change)", key)
        end
    end)
end
--- 诊断：某个 settle key 的跳过/执行次数。
function M.settle_stats(key)
    local st = _watch[tostring(key or "")]
    if not st then return nil end
    return { skipped = st.skipped, fired = st.fired }
end
--- 撤销一个还没执行的延迟任务。
function M.cancel(key)
    local entry = _timers[tostring(key or "")]
    if not entry then return false end
    entry.cancelled = true
    Timer.cancel("repaint.db." .. key)
    _timers[key] = nil
    return true
end
--- 撤销一个尚未发出的 paint 合并任务（例如全屏页面打开后，旧的局部恢复已过期）。
function M.cancel_paint(key)
    key = tostring(key or "")
    local pending = _paints[key]
    if not pending then return false end
    _paints[key] = nil
    Timer.cancel("repaint.paint." .. key)
    return true
end
--- 撤销全部（视图关闭时用，避免关掉之后还对着旧 widget 刷新）。
function M.cancel_all()
    for key, entry in pairs(_timers) do
        entry.cancelled = true
        _timers[key] = nil
    end
    for key, pending in pairs(_paints) do
        _paints[key] = nil
    end
    -- 句柄统一在 Timer 里，按前缀一次撤干净（含 pending.timer 与 freeze 看门狗）
    Timer.cancel_prefix("repaint.")
end
--- 诊断/测试用：某个 key 是否还有待执行任务。
function M.is_pending(key)
    local entry = _timers[tostring(key or "")]
    return entry ~= nil and entry.cancelled ~= true
end
--- 诊断/测试用：当前排队的 key 数量。
function M.pending_count()
    local n = 0
    for _, entry in pairs(_timers) do
        if not entry.cancelled then n = n + 1 end
    end
    return n
end
--- 一行汇总，供自动验收日志和真机排查使用。
function M.stats_line()
    local s = M.stats
    return string.format(
        "paint req=%d issued=%d merged=%d full req=%d issued=%d merged=%d debounce call=%d cancel=%d run=%d",
        s.paint_requests, s.paint_issued, s.paint_merged,
        s.full_requests, s.full_issued, s.full_merged,
        s.debounce_calls, s.debounce_cancelled, s.debounce_runs)
end
M.disable_auto_full_refresh()
return M
