-- xread/feature/feature_open_html.lua
-- 原函数 225 行，长期挂在上帝对象上，与插件装配逻辑无关；拆出后 main.lua 只留委托，
-- 行为零改动，依赖通过 ctx 注入（不在模块里反向 require main）。
--
-- 这段流程承担三件事，改动时都要顾到：
--   1) 换章不闪首页/白屏：冻结重绘 → 新阅读器 show → 再恢复（owned_freeze 代次保护）；
--   2) 换章期间页脚门控（footer_gate + footer_gate_gen），6.5s 硬兜底；
--   3) 打开失败/超时的重试与代次收敛（_open_gen / _open_retry）。
local Safe = require("xread.core.err").scope("featureopenhtml")
local M = { name = "open_html" }
local Plog = require("xread.core.plog")
local MessageBox = require("xread.panels.message_box")
local Trace = require("xread.core.trace")
local Timer = require("xread.core.timer")
--- ctx 需要：Context / Perf / Repaint / SHARED / UIManager / Autotest /
---           autotest_now / wallClock / guard / Lifecycle（组合根注入）
--- Lifecycle 由 ctx 传入，避免新增 feature→core 依赖边。
function M.open(ctx, self, path, after_open)
    local Context, Perf, Repaint = ctx.Context, ctx.Perf, ctx.Repaint
    local SHARED, UIManager, Autotest = ctx.SHARED, ctx.UIManager, ctx.Autotest
    local autotest_now, wallClock, guard, L = ctx.autotest_now, ctx.wallClock, ctx.guard, ctx.Lifecycle
    Perf.begin("reader_open")
    -- 连点跳章时后一次必须接管前一次。
    local target_path = tostring(path or "")
    self._open_target_path = target_path
    local open_scope = L.open("open_html", "open_html")
    local open_gen = (self._open_gen or 0) + 1
    self._open_gen = open_gen
    self._open_retry = 0
    -- 根因：switchDocument 先 onClose 旧阅读器、异步建新阅读器，中间 forceRePaint()
    -- 会把窗口栈里的底衬（我的首页/书架）画出来 → 闪首页。
    -- 正解：用 KOReader 官方 setSuspendRepaints 冻结重绘三函数（setDirty/_refresh/_repaint），
    -- 从发起切换到新阅读器 show 完成之间屏幕保持旧正文；恢复后一次全刷画出新正文，
    -- 中间帧完全不显示。网络/文件/事件照常跑，watchdog 6s 兜底防卡死。
    -- 所有权：只有确实由我们启动的冻结才由我们恢复，避免误解除 KOReader 内部的 suspend。
    local owned_freeze = false
    local freeze_gen = nil
    local settle_painted = false
    SHARED.tasks:set("open_flow", "doc_switching", true)
    -- 格式不支持」两条路径上直接 return、永不触发 after_open_callback；没有兜底时
    -- 标志一旦置上就永久为真：进度不落盘、关书不清缓存、跳章守卫全卡死。
    SHARED.tasks:set("open_flow", "doc_switching_gen", (SHARED.tasks:get("doc_switching_gen") or 0) + 1)
    local switch_gen = SHARED.tasks:get("doc_switching_gen")
    -- 换章走 switchDocument 会在 ReaderUI:init 里重跑 onReaderReady，此时新正文
    -- footer:updateFooterText(true) 会「只重绘页尾区域并立即局部刷」
    -- （readerfooter.lua 的 force_repaint 分支），于是新页码先落地、正文后落地。
    -- 这里在换文档期间关掉「单独刷页尾」，文本照常更新，交给正文那一帧一起画。
    -- 6.5s 硬兜底：换文档流程异常时不能把门控永久留在开着的状态。
    SHARED.tasks:set("open_flow", "footer_gate", true)
    -- 会在本次开章期间到点，把本次刚置上的 gate 清掉（实测 gate 恒为 nil，门控形同虚设）。
    -- 与 repaint.lua 里 surface_gen 的处理方式一致：只允许「自己那一代」清自己。
    SHARED.tasks:set("open_flow", "footer_gate_gen", (SHARED.tasks:get("footer_gate_gen") or 0) + 1)
    local gate_gen = SHARED.tasks:get("footer_gate_gen")
    -- 十有八九是这扇门还开着，日志里能直接看到何时关、有没有按时关。
    Plog.dlogd("footer_gate", "on gen=%d path=%s", gate_gen,
        tostring(path and path:match("[^/\\]+$")))
    Timer.fire("open_html", 6.5, function()
        -- 只清「自己这一代」：连点换章时后一次已接管，前一次的兜底不能误清。
        if SHARED.tasks:get("doc_switching_gen") == switch_gen and SHARED.tasks:get("doc_switching") then
            Plog.dlogw("doc_switch", "timeout clear gen=%d", switch_gen)
            SHARED.tasks:set("open_flow", "doc_switching", nil)
        end
        if SHARED.tasks:get("footer_gate_gen") == gate_gen then
            if SHARED.tasks:get("footer_gate") then Plog.dlogd("footer_gate", "off gen=%d after=6.5s", gate_gen) end
            SHARED.tasks:set("open_flow", "footer_gate", nil)
        end
    end, open_scope)
    local ReaderUI = require("apps/reader/readerui")
    local function rollback_doc_switch()
        local snap = self._open_session_snapshot
        if not snap or snap.target ~= path then return end
        self._open_session_snapshot = nil
        for k, v in pairs(snap.values or {}) do SHARED.session:set(k, v) end
        if not snap.had_book and SHARED.services.open_book
            and type(SHARED.services.open_book._cancelOpenBook) == "function" then
            SHARED.services.open_book._cancelOpenBook(self)
        end
    end
    -- 前向声明：resumeAndThen 的重试分支要用到它（真正赋值在下面 show 之前）
    local wrapped_after_open
    local function resumeAndThen()
        if open_gen ~= self._open_gen then return end
        if self._open_target_path ~= target_path then return end
        if SHARED.session:get("txt_path") ~= target_path then return end
        -- F5：先确认当前文档就是目标路径再放冻结恢复；不匹配时保持冻结并切换一次，避免先画旧帧再切换。
        local inst = ReaderUI.instance
        local cur_file = inst and inst.document and inst.document.file
        if open_gen == self._open_gen and cur_file ~= path
            and (self._open_retry or 0) < 2 then
            self._open_retry = (self._open_retry or 0) + 1
            Plog.dlogw("open_retry", "want=%s got=%s try=%d", tostring(path),
                tostring(cur_file), self._open_retry)
            Timer.fire("open_html", 0.5, function()
                if open_gen ~= self._open_gen then return end
                guard(function()
                    local tf = io.open(path, "rb")
                    if tf then tf:close() end
                    local i2 = ReaderUI.instance
                    if i2 and i2.document then
                        i2:switchDocument(path, true, wrapped_after_open)
                    end
                end)
            end, open_scope)
            return
        end
        -- 先把本地章装好；这里在恢复重绘（真正上屏那一拍）前等云端结论落定：
        -- 未落定就每 50ms 探一次（最多到 CLOUD_WAIT_MS）；结论若为「云端更靠后」，
        -- 云端回调已抢先接管到云端章（本代次冻结随新开书代次作废，不会画本地章）。
        local gate = self._open_cloud_gate
        if gate and gate.active then
            if not gate.resolved and gate.now_ms and gate.now_ms() < gate.deadline then
                Timer.fire("open_html", 0.05, function() guard(resumeAndThen) end, open_scope)
                return
            end
            gate.active = false
            self._open_cloud_gate = nil
            if not gate.resolved then
                Plog.dlogw("sync_open", "prepaint_wait_timeout local=%d", gate.start)
            end
        end
        local cur_snap = self._open_session_snapshot
        if cur_snap and cur_snap.target == path then self._open_session_snapshot = nil end
        if owned_freeze then
            owned_freeze = false
            -- 已换成 Repaint.suspend_render/resume_render 的自带实现。
            local resumed = false
            -- resume_render 内部已解除冻结并排唯一一次整屏 full（新文档首帧），
            -- 不再追加第二次 full（同 tick 重复标脏）。
            guard(function() resumed = Repaint.resume_render(freeze_gen) end)
            -- 否则量的还是「发起刷」，和 reader_open 是同一个盲区。
            guard(function()
                Repaint.on_after_paint(function()
                    settle_painted = true
                    local e2e = self._open_e2e
                    if not e2e then return end
                    self._open_e2e = nil
                    Perf.finish("first_frame", string.format(
                        "cached_first=%s sync_on_open=%s comic=%s cloud_ms=%s prefetch_ms=%s",
                        tostring(e2e.cached_first == true), tostring(e2e.sync_open == true),
                        tostring(e2e.comic == true), tostring(e2e.cloud_ms or -1),
                        tostring(e2e.prefetch_ms or -1)))
                end)
            end)
            if not resumed then
                -- 冻结已被更新的一次换章接管：恢复与 settle 都交给它，这里不再补刷，
                SHARED.tasks:set("open_flow", "doc_switching", nil)
                if after_open then Safe.safe(after_open) end
                return
            end
            Timer.next_tick(function()
                local watch = { base = Repaint.screen_fingerprint(), skipped = 0, fired = 0,
                    skip = function() return settle_painted or open_gen ~= self._open_gen end }
                Repaint.full_if_changed("reader.switch.settle1", 0.35, watch)
                Repaint.full_if_changed("reader.switch.settle2", 1.1, watch)
            end, open_scope)
        end
        Timer.fire("open_html", 1.15, function()
            if SHARED.tasks:get("footer_gate_gen") == gate_gen then
                if SHARED.tasks:get("footer_gate") then
                    Plog.dlogd("footer_gate", "off gen=%d after=1.15s", gate_gen)
                end
                SHARED.tasks:set("open_flow", "footer_gate", nil)
            end
        end, open_scope)
        Plog.dlogd("open_done", "want=%s got=%s retry=%s gate_gen=%s",
            tostring(path and path:match("[^/\\]+$")),
            tostring(cur_file and cur_file:match("[^/\\]+$")),
            tostring(self._open_retry or 0), tostring(gate_gen))
        SHARED.tasks:set("open_flow", "doc_switching", nil)
        if after_open then Safe.safe(after_open) end
        Timer.next_tick(function()
            guard(function()
                local ui = SHARED.runtime:get("ui") or ReaderUI.instance
                if ui and ui.toc and ui.toc.onUpdateToc then
                    ui.toc:onUpdateToc()
                end
            end)
        end, open_scope)
    end
    local resume_tries = 0
    local function waitReaderShown()
        if open_gen ~= self._open_gen then return end
        local inst = ReaderUI.instance
        local shown = false
        if inst and inst.document and inst.document.file == path then
            local stack = UIManager._window_stack
            if type(stack) == "table" then
                for i = #stack, 1, -1 do
                    if stack[i].widget == inst then shown = true break end
                end
            end
        end
        resume_tries = resume_tries + 1
        if shown then
            guard(function() SHARED.services.mem_guard.guard(self, "open") end)
            resumeAndThen()
        elseif resume_tries > 60 then
            Plog.dlogw("open_wait_timeout", "want=%s tries=%d", tostring(path), resume_tries)
            if open_gen == self._open_gen then
                self._open_gen = (self._open_gen or 0) + 1
                SHARED.tasks:set("open_flow", "doc_switching", nil)
                SHARED.tasks:set("open_flow", "footer_gate", nil)
                guard(function()
                    local f = self._chapter_switch_finish
                    if type(f) == "function" then f() end
                end)
                if owned_freeze then
                    owned_freeze = false
                    guard(function() Repaint.resume_render(freeze_gen) end)
                end
                guard(rollback_doc_switch)
                guard(function() MessageBox.toast(T(_("打开这一话失败，已停留在当前页")), 2.5) end)
            end
            return
        else
            Timer.fire("open_html", 0.05, waitReaderShown, open_scope)
        end
    end
    wrapped_after_open = function()
        Timer.next_tick(waitReaderShown, open_scope)
    end
    Timer.next_tick(function()
        if open_gen ~= self._open_gen then return end
        local tries = 0
        freeze_gen = Repaint.suspend_render(6)
        owned_freeze = (freeze_gen ~= nil)
        local function doOpen()
            if open_gen ~= self._open_gen then return end
            tries = tries + 1
            local active = Context.reader() or (self.ui and self.ui.document and self.ui) or nil
            if active then
                self._opening_book, self._opening_book_key = false, nil
                if active.document.file == path then
                    local tf = io.open(path, "rb")
                    if tf then tf:close() end
                end
                local ok_switch = Safe.safe(function()
                    active:switchDocument(path, true, wrapped_after_open)
                end)
                if not ok_switch then
                    self._opening_book = false
                    SHARED.tasks:set("open_flow", "doc_switching", nil)
                    SHARED.tasks:set("open_flow", "footer_gate", nil)
                    if freeze_gen then guard(function() Repaint.resume_render(freeze_gen) end) end
                    guard(rollback_doc_switch)
                    guard(function()
                        MessageBox.toast(T(_("打开这一话失败，已停留在当前页")), 2.5)
                    end)
                    Plog.dlogw("open_path", "switch_failed want=%s",
                        tostring(path and path:match("[^/\\]+$")))
                    return
                end
                Plog.dlogd("open_path", "path=switch reuse=%s want=%s",
                    tostring(active == ReaderUI.instance), tostring(path and path:match("[^/\\]+$")))
                Plog.tlogd("open.show", "path=switch reuse=%s cost_ms=%d",
                    tostring(active == ReaderUI.instance),
                    math.floor(((Trace.open_trace_t0 and (wallClock() - Trace.open_trace_t0)) or 0) * 1000))
                Perf.finish("reader_open", "switch")
                if os.getenv("XREAD_AUTOTEST") == "opentime" then
                    Autotest.log("opentime: reader_shown="
                        .. autotest_now())
                end
                return
            end
            if ReaderUI.instance ~= nil and tries < 6 then
                Timer.fire("open_html", 0.1, function() guard(doOpen) end, open_scope)
                return
            end
            self._opening_book = false
            Plog.dlogd("open_path", "path=show want=%s waited=%d",
                tostring(path and path:match("[^/\\]+$")), tries)
            Plog.tlogd("open.show", "path=show waited=%d cost_ms=%d", tries,
                math.floor(((Trace.open_trace_t0 and (wallClock() - Trace.open_trace_t0)) or 0) * 1000))
            guard(function() ReaderUI:showReader(path, nil, true, nil, wrapped_after_open) end)
            Perf.finish("reader_open", "show")
            if os.getenv("XREAD_AUTOTEST") == "opentime" then
                Autotest.log("opentime: reader_shown="
                    .. autotest_now())
            end
        end
        guard(doOpen)
    end, open_scope)
end
return M
