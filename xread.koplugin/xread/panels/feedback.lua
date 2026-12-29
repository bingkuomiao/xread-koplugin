-- xread/panels/feedback.lua
-- 0.6.216：从 main.lua 抽出的统一提示/后台网络调度门面。
-- 只负责 UI 反馈与调度，不持有业务状态；依赖由 attach() 显式注入。
local UIManager = require("ui/uimanager")
local MessageBox = require("xread.panels.message_box")
local Autotest = require("xread.core.autotest")
local Err = require("xread.core.err")
local Plog = require("xread.core.plog")
local ffiutil = require("ffi/util")
local _ = require("gettext")
local Timer = require("xread.core.timer")
local Subproc = require("xread.core.subproc")
local M, api = {}, {}
function M.attach(XRead, env)
    local reapSubProcessAsync, Shared = env.reapSubProcessAsync, env.SHARED; env.SHARED.services.feedback = api
    -- ---------- UI 辅助 ----------
    -- 统一提示：所有 InfoMessage 都从这里出，保证样式（白底黑边黑字居中）一致。
    --
    -- 常没读完就没了，用户只能反复触发同一个错误去「抢读」。
    -- 现在固定「知道了」按钮 + 右上角 ✕ 两个出口，也支持点卡片外区域关闭（dismissable=true），
    -- 点卡片内部空白不关闭。
    --- 提示卡（统一走 dialog_card.Card）。
    ---
    --- 分层由调用点显式给出，本函数不再对文案做「找冒号 / 匹配失败$ / 抠末尾括号」
    --- 的隐式猜测——那种做法文案一改标点就错位，且会对本不需要分层的普通提示误伤。
    --- 两种用法：
    ---   showInfo("纯文本")                            —— 整句作为 msg，不解析
    ---   showInfo{ title="失败：", msg="连接超时", note="（服务器无响应）" }
    --- 的第二参数 timeout 早已废弃、传了也不生效，相关传参已一并清除。
    --- 自动演验收只认 notice_shown/closed 的 id，len 保留为拼接全文长度以兼容旧日志。
    function api.showInfo(self, text_or_opts)
        local title, msg, note, window_title
        if type(text_or_opts) == "table" then
            local o = text_or_opts
            title = o.title
            msg = o.msg or o.text
            note = o.note
            -- 仅少数需要把标题当语义的地方用（如检查更新），其余保持统一门面。
            window_title = o.window_title
        else
            msg = tostring(text_or_opts or "")
        end
        if (not msg or msg == "") and not (title and title ~= "") then return end
        -- 调用点过去会把语义塞进 title（登录失败 / 下载失败 / 账号已保存但重登失败…），
        -- 标题统一后这些语义并入正文，避免「一律操作提示」把有用信息吞掉。
        -- 注意：带操作按钮的确认框（confirm / showBackendIssue）不经过本门面，
        -- 它们的语义标题（下载书籍 / 缓存书籍 / 删除书籍 / 检查更新…）照旧保留。
        if title and title ~= "" then
            title = tostring(title)
            if title ~= _("操作提示") then
                msg = tostring(msg or "")
                if msg == "" then
                    msg = title
                elseif not msg:find(title, 1, true) then
                    msg = title .. "\n" .. msg
                end
            end
        end
        title = window_title and tostring(window_title) or _("操作提示")
        -- 每个提示一个序号：自动演验收据此断言「同一张卡没有被自动关掉」
        self._notice_seq = (self._notice_seq or 0) + 1
        local id = self._notice_seq
        if Autotest.enabled() then
            local full = (title or "") .. (msg or "") .. (note or "")
            self._last_notice_text = tostring(msg or "") .. " || " .. tostring(note or "")
            Autotest.log("notice_shown id=" .. tostring(id) .. " len=" .. tostring(#full))
        end
        MessageBox.show{
            title = title,
            msg = msg,
            note = note,
            dismissable = true,
            buttons = { { text = _("知道了"), bold = true } },
            on_close = function()
                if Autotest.enabled() then
                    Autotest.log("notice_closed id=" .. tostring(id))
                end
            end,
        }
    end
    -- 后台同步网络任务是否该让路：首页/书架之上盖了弹层（更多/设置/账号等）时，
    -- 同步 HTTP 会卡住 UI 线程，导致弹层里的点击要等十几秒才有反应。
    -- 判定方式：栈顶可见 widget 不是首页/书架视图本身，就认为有弹层，后台任务改期。
    function api.uiHasOverlay(self)
        local top = UIManager:getTopmostVisibleWidget()
        if not top then return false end
        if top == self._home_view or top == self._shelf_view then return false end
        return true
    end
    -- 同步网络后台任务：弹层打开期间改期再跑（每 1.5s 重试，最多等 60s 就放弃）。
    -- 这些请求阻塞 UI 线程，若在弹层里触发，点选项会卡到请求结束才响应。
    --- 把「结果只影响缓存」的同步网络请求丢到子进程跑，UI 线程零阻塞。
    -- 回首页 1s 后的书架静默刷新），后端一慢就把 UI 冻住好几秒；用户看到的是
    -- 「点阅读X/插件管理没反应，过很久才恢复」。这两处的结果本来只写缓存，
    -- 晚几秒完全无所谓，没有理由占着主线程。
    -- 返回 true 表示已经交给子进程；false 表示环境没有 ffiutil（极老版本），
    function api.spawnNetTask(self, fn, on_done, scope)
        scope = scope or Timer.app_scope()
        if not (ffiutil and type(ffiutil.runInSubProcess) == "function") then return false end
        local ok, pid = Err.safe("net", "net.fork", nil, ffiutil.runInSubProcess, function()
            Err.safe("net", "net.task", nil, fn)
        end, false)
        if ok and type(pid) == "number" then
            if type(on_done) == "function" then
                Subproc.watchPid(pid, {
                    scope = scope,
                    interval = 0.5,
                    first = 0.5,
                    max_tries = 20,
                    on_done = on_done,
                })
            else
                local track_entry = Subproc.track(pid, nil, scope)
                Subproc.watchPid(pid, {
                    scope = scope,
                    interval = 0.5,
                    first = 0.5,
                    max_tries = 40,
                    on_done = function()
                        if track_entry then
                            local LC = package.loaded["xread.core.lifecycle"]
                            if LC and type(LC.remove_cleanup) == "function" then LC.remove_cleanup(track_entry) end
                            track_entry = nil
                        end
                    end,
                })
            end
            return true, pid
        end
        return false
    end
    function api.scheduleNetJob(self, delay, job, max_wait, scope)
        scope = scope or Timer.app_scope()
        local waited = 0
        local function attempt()
            if not Shared.services.backend._backendUsable(self) then return end
            if api.uiHasOverlay(self) and waited < (max_wait or 60) then
                waited = waited + 1.5
                Timer.fire("feedback", 1.5, attempt, scope)
                return
            end
            local ok_job, err_job = Err.safe("misc", "netjob.run", nil, job)
            if not ok_job then
                Plog.dlogw("netjob", "fail id=%s", tostring(err_job))
            end
        end
        Timer.fire("feedback", delay or 0, attempt, scope)
    end
end
return M
