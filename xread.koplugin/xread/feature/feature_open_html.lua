-- xread/feature/feature_open_html.lua
-- 0.6.232：从 main.lua 拆出的「打开文档 / 换章不闪屏」流程（原 XRead:_openHtmlSeamless）。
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
local MessageBox = require("xread.ui.message_box")

local Trace = require("xread.core.trace")
local Timer = require("xread.core.timer")
--- ctx 需要：Context / Perf / Repaint / SHARED / UIManager / Autotest /
---           autotest_now / wallClock / guard
function M.open(ctx, self, path, after_open)
    local Context, Perf, Repaint = ctx.Context, ctx.Perf, ctx.Repaint
    local SHARED, UIManager, Autotest = ctx.SHARED, ctx.UIManager, ctx.Autotest
    local autotest_now, wallClock, guard = ctx.autotest_now, ctx.wallClock, ctx.guard
    Perf.begin("reader_open")
    -- 0.6.176：本次开文档的代次。只在「还是同一次请求」时才允许重试/收敛，
    -- 连点跳章时后一次必须接管前一次。
    local open_gen = (self._open_gen or 0) + 1
    self._open_gen = open_gen
    self._open_retry = 0
    -- 0.6.113：换章「闪首页 / 闪白屏」的正解。
    -- 根因：switchDocument 先 onClose 旧阅读器、异步建新阅读器，中间 forceRePaint()
    -- 会把窗口栈里的底衬（我的首页/书架）画出来 → 闪首页。
    -- 纯色全屏 widget 遮挡会在旧阅读器还在时整屏刷成纯色 → 闪白屏，故不可用（0.6.112 教训）。
    -- 正解：用 KOReader 官方 setSuspendRepaints 冻结重绘三函数（setDirty/_refresh/_repaint），
    -- 从发起切换到新阅读器 show 完成之间屏幕保持旧正文；恢复后一次全刷画出新正文，
    -- 中间帧完全不显示。网络/文件/事件照常跑，watchdog 6s 兜底防卡死。
    -- 所有权：只有确实由我们启动的冻结才由我们恢复，避免误解除 KOReader 内部的 suspend。
    local owned_freeze = false
    local freeze_gen = nil
    -- 0.6.116：标记「正在换文档」，让 onCloseDocument 区分跳章与真正退出（退出才清缓存）
    SHARED.doc_switching = true
    -- 0.7.18（P1）：带上代次，配合下面的 6.5s 硬兜底。showReader 在「文件不存在 /
    -- 格式不支持」两条路径上直接 return、永不触发 after_open_callback；没有兜底时
    -- 标志一旦置上就永久为真：进度不落盘、关书不清缓存、跳章守卫全卡死。
    SHARED.doc_switching_gen = (SHARED.doc_switching_gen or 0) + 1
    local switch_gen = SHARED.doc_switching_gen
    -- 0.6.129：换文档窗口门控。
    -- 换章走 switchDocument 会在 ReaderUI:init 里重跑 onReaderReady，此时新正文
    -- 还没有 show/绘制，而页尾文本已经变成新页码。0.6.128 里 onReaderReady 路径上的
    -- footer:updateFooterText(true) 会「只重绘页尾区域并立即局部刷」
    -- （readerfooter.lua 的 force_repaint 分支），于是新页码先落地、正文后落地。
    -- 这里在换文档期间关掉「单独刷页尾」，文本照常更新，交给正文那一帧一起画。
    -- 6.5s 硬兜底：换文档流程异常时不能把门控永久留在开着的状态。
    SHARED.footer_gate = true
    -- 0.6.130：门控必须带代次。连点换章时，上一次的 6.5s 兜底 / 1.15s 解锁定时器
    -- 会在本次开章期间到点，把本次刚置上的 gate 清掉（实测 gate 恒为 nil，门控形同虚设）。
    -- 与 repaint.lua 里 surface_gen 的处理方式一致：只允许「自己那一代」清自己。
    SHARED.footer_gate_gen = (SHARED.footer_gate_gen or 0) + 1
    local gate_gen = SHARED.footer_gate_gen
    -- 0.6.176：门控开关本身也落一行调试日志——「页脚文本更新了但没重绘」
    -- 十有八九是这扇门还开着，日志里能直接看到何时关、有没有按时关。
    Plog.dlogd("footer_gate", "on gen=%d path=%s", gate_gen,
        tostring(path and path:match("[^/\\]+$")))
    Timer.fire("open_html", 6.5, function()
        -- 0.7.18（P1）：换文档标志同样要有硬兜底（与 footer_gate 共用同一个 6.5s 代次）。
        -- 只清「自己这一代」：连点换章时后一次已接管，前一次的兜底不能误清。
        if SHARED.doc_switching_gen == switch_gen and SHARED.doc_switching then
            Plog.dlogw("doc_switch", "timeout clear gen=%d", switch_gen)
            SHARED.doc_switching = nil
        end
        if SHARED.footer_gate_gen == gate_gen then
            if SHARED.footer_gate then Plog.dlogd("footer_gate", "off gen=%d after=6.5s", gate_gen) end
            SHARED.footer_gate = nil
        end
    end)
    local ReaderUI = require("apps/reader/readerui")
    -- 前向声明：resumeAndThen 的重试分支要用到它（真正赋值在下面 show 之前）
    local wrapped_after_open
    local function resumeAndThen()
        -- 0.7.24（P0-b）：首帧前云端判定闸门。本地缓存命中时开书不再先等云端，
        -- 而是先把本地章装好；这里在恢复重绘（真正上屏那一拍）前等云端结论落定：
        -- 未落定就每 50ms 探一次（最多到 CLOUD_WAIT_MS）；结论若为「云端更靠后」，
        -- 云端回调已抢先接管到云端章（本代次冻结随新开书代次作废，不会画本地章）。
        local gate = self._open_cloud_gate
        if gate and gate.active then
            if not gate.resolved and gate.now_ms and gate.now_ms() < gate.deadline then
                Timer.fire("open_html", 0.05, function() guard(resumeAndThen) end)
                return
            end
            gate.active = false
            self._open_cloud_gate = nil
            if not gate.resolved then
                Plog.dlogw("sync_open", "prepaint_wait_timeout local=%d", gate.start)
            end
        end
        if owned_freeze then
            owned_freeze = false
            -- 0.6.133：原生 setSuspendRepaints 在多数机型/版本上不存在（v2026.07.1 就没有），
            -- 已换成 Repaint.suspend_render/resume_render 的自带实现。
            local resumed = false
            guard(function() resumed = Repaint.resume_render(freeze_gen) end)
            guard(function() Repaint.setDirty(nil, "full") end)
            -- 0.7.20（P2）：这一帧就是用户看到的首帧。挂在「上屏完成」而不是 setDirty，
            -- 否则量的还是「发起刷」，和 reader_open 是同一个盲区。
            guard(function()
                Repaint.on_after_paint(function()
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
                -- 否则连点换章会叠出多次整屏全刷（真机就是连闪几下黑屏）。
                SHARED.doc_switching = nil
                if after_open then Safe.safe(after_open) end
                return
            end
            -- 0.6.122 根治「换章残留 + 过一会才显示全」：
            -- reader 刚进窗口栈时 crengine 正文尚未渲染完，恢复瞬间的第一刷只会
            -- 画出半屏正文/底衬残影，随后靠正文自己的局部 dirty 慢慢补上——
            -- 真机表现为「先看到残留，过一段时间才显示全」。
            -- 0.6.133：冻结真正生效后，原来「0.35s / 1.1s 无条件各补一次整屏 full」
            -- 在快设备上是纯浪费（实测三帧 MD5 完全一致，每换章多黑闪两次）。
            -- 改成比对缓冲指纹：画面没变就不刷，慢设备上迟到的重绘仍会被清掉。
            UIManager:nextTick(function()
                local base = Repaint.screen_fingerprint()
                Repaint.full_if_changed("reader.switch.settle1", 0.35, base)
                Repaint.full_if_changed("reader.switch.settle2", 1.1, base)
            end)
        end
        -- 0.6.129：换文档结束后再解锁页尾单独刷新（0.35s/1.1s 两次 settle 全刷之后再放行），
        -- 让「新页码」第一次出现在屏幕上时，一定与正文的整屏刷同一帧。
        Timer.fire("open_html", 1.15, function()
            if SHARED.footer_gate_gen == gate_gen then
                if SHARED.footer_gate then
                    Plog.dlogd("footer_gate", "off gen=%d after=1.15s", gate_gen)
                end
                SHARED.footer_gate = nil
            end
        end)
        -- 0.6.178 清理：删掉 0.6.175 的「换章后 2.4s 再补一帧整屏」。
        -- 那帧是为「页脚文本更新了但像素没刷」打的补丁；现在落点重算会显式
        -- setDirty(footer,"ui")，换文档也有 settle1/2 两帧整屏，这一帧纯多余，
        -- 只会在换章后多闪一次。
        -- 0.6.176：确认真换成了目标文档。switchDocument 偶发静默失败（旧 reader
        -- 正在拆除 / 同路径重载被忽略），屏上还是上一份文档，而记账已经写成新章：
        -- 页脚自此永久钉在落点章（真机日志：正文所在文档 11 章 66 页、记账 1 章）。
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
                    local tf = io.open(path, "a")
                    if tf then tf:close() end
                    local i2 = ReaderUI.instance
                    if i2 and i2.document then
                        i2:switchDocument(path, true, wrapped_after_open)
                    end
                end)
            end)
            return
        end
        -- 0.6.176：换文档收尾记一行：期望文件 vs 实际文件、试了几次。
        -- 两者不一致 = 屏上是旧文档而记账已是新章，页脚从此会一直错章。
        Plog.dlogd("open_done", "want=%s got=%s retry=%s gate_gen=%s",
            tostring(path and path:match("[^/\\]+$")),
            tostring(cur_file and cur_file:match("[^/\\]+$")),
            tostring(self._open_retry or 0), tostring(gate_gen))
        -- 0.6.116：换文档完成，清除 switching 标志（onReaderReady 也会清，双保险）
        SHARED.doc_switching = nil
        if after_open then Safe.safe(after_open) end
        -- 0.6.175：换文档后原生 TOC 表可能还挂着上一份文档的条目。
        -- ReaderToc 的 toc 是懒加载的（resetToc 只是置 nil，fillToc 到用时才建），
        -- switchDocument 不会主动 reset，于是页脚拿旧文档的条目算新文档的章节：
        -- 「正文第175章、页尾还是第174章」「跳章后 1/69」都是这么来的。
        -- 新 ReaderUI 就绪后主动让它重建一次。inst 与 SHARED.ui 通常是同一个，
        -- 0.6.178 起只调一次：重建要重新解析整份文档，调两次是纯浪费。
        UIManager:nextTick(function()
            guard(function()
                local ui = SHARED.ui or ReaderUI.instance
                if ui and ui.toc and ui.toc.onUpdateToc then
                    ui.toc:onUpdateToc()
                end
            end)
        end)
    end
    -- 0.6.117 关键修复：换章「残留书架/首页、要再点一下才见正文」。
    -- 根因：after_open 在 ReaderUI:init 里触发（readerui.lua:526），早于 UIManager:show(reader)。
    -- 旧代码固定 0.12s 后恢复重绘；KPW3 等慢设备上 crengine 渲染 + show 可能超过 0.12s，
    -- 恢复瞬间新 reader 还没进窗口栈，setDirty(nil,"full") 画的是栈底衬（书架/首页）→ 残影，
    -- 用户再点一下触发重绘才显示正文。
    -- 正解：冻结期间 reader 仍会正常 show 进栈（只是 setDirty 被 NOP 不重绘），
    -- 轮询窗口栈确认「新 reader 已 show 且是当前文档」后再恢复重绘并全刷，画的一定是正文。
    -- 3s / 60 次兜底（早于 watchdog 6s），避免极慢设备卡死。
    local resume_tries = 0
    local function waitReaderShown()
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
        if shown or resume_tries > 60 then
            -- 0.6.198：开书落定后做一次水位检查（新文档/新分片刚进内存，是峰值时刻）
            guard(function() self:memGuard("open") end)
            resumeAndThen()
        else
            Timer.fire("open_html", 0.05, waitReaderShown)
        end
    end
    wrapped_after_open = function()
        -- after_open 触发时新 reader 尚未 show，延后到下一 tick 开始轮询窗口栈
        UIManager:nextTick(waitReaderShown)
    end
    UIManager:nextTick(function()
        local tries = 0
        -- 仅当当前没有其它 suspend 在跑时由我们冻结；重绘恢复交给 resumeAndThen。
        -- 0.6.133：不再依赖 KOReader 的 setSuspendRepaints（多数版本没有，pcall 会静默
        -- 失败导致冻结 + settle 全是死代码）；Repaint.suspend_render 内部自带 watchdog。
        freeze_gen = Repaint.suspend_render(6)
        owned_freeze = (freeze_gen ~= nil)

        local function doOpen()
            tries = tries + 1
            -- 0.6.195 起改由 Context 统一判定：能 switchDocument 的实例 = 有 document
            -- 且还在窗口栈里；0.6.198 把这段判断收敛到 xread/core/context.lua 一处。
            local active = Context.reader() or (self.ui and self.ui.document and self.ui) or nil
            if active then
                self._opening_book = false
                -- 同一路径重复打开时 KOReader/crengine 可能认为"文件没变"而不真正重载，
                -- 表现就是点同一本书同一章「没反应」。touch 一下 mtime 强制失效。
                if active.document.file == path then
                    local tf = io.open(path, "a")
                    if tf then tf:close() end
                end
                -- 0.6.259：switchDocument 抛错必须就地吃掉。它跑在 UIManager 的
                -- nextTick 任务里，异常会冒到 _checkTasks/run，KOReader 会弹
                -- 「格式不支持」并拆掉阅读器 —— 一个坏包就把用户踢出整本书。
                local ok_switch = Safe.safe(function()
                    active:switchDocument(path, true, wrapped_after_open)
                end)
                if not ok_switch then
                    self._opening_book = false
                    SHARED.doc_switching = nil
                    SHARED.footer_gate = nil
                    if freeze_gen then guard(function() Repaint.resume_render(freeze_gen) end) end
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
            -- 刚从阅读返回时旧 ReaderUI 可能还在拆除中，立即 showReader 会静默失败
            -- （表现为返回后点同一本书没反应、过一会儿才行）。
            -- 0.6.195：没有可复用实例时也要快——只等最多 0.6s（6×100ms），
            -- 拆不完就交给 showReader 自己收尾（它会先 closing reader 再建新的）。
            if ReaderUI.instance ~= nil and tries < 6 then
                Timer.fire("open_html", 0.1, function() guard(doOpen) end)
                return
            end
            self._opening_book = false
            Plog.dlogd("open_path", "path=show want=%s waited=%d",
                tostring(path and path:match("[^/\\]+$")), tries)
            Plog.tlogd("open.show", "path=show waited=%d cost_ms=%d", tries,
                math.floor(((Trace.open_trace_t0 and (wallClock() - Trace.open_trace_t0)) or 0) * 1000))
            -- showReader 的 after_open_callback 是第 5 参（readerui.lua:616）。
            guard(function() ReaderUI:showReader(path, nil, true, nil, wrapped_after_open) end)
            Perf.finish("reader_open", "show")
            if os.getenv("XREAD_AUTOTEST") == "opentime" then
                Autotest.log("opentime: reader_shown="
                    .. autotest_now())
            end
        end
        -- 0.6.259：整条 doOpen 再兜一层，任何异常都只记日志，不冒到 UIManager。
        guard(doOpen)
    end)
end

return M
