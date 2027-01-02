local Safe = require("xread.core.err").scope("backend")
local logger = require("logger")
local Plog = require("xread.core.plog")
local _ = require("gettext")
local T = require("ffi/util").template
local UIManager = require("ui/uimanager")
local Trapper = require("ui/trapper")
local Autotest = require("xread.core.autotest")
local function current_auth_epoch(self)
    return tonumber(self._auth_seq) or 0
end
local function auth_epoch_is(self, epoch)
    return (tonumber(self._auth_seq) or 0) == (tonumber(epoch) or 0)
end
local function reset_account_cache(self, shared)
    Safe.safe(function() self.meta_cache:clearShelf() end)
    self._home_account_stale = true
    self._home_shelf_page = 1
    self._home_refresh_at = 0
    self._home_refresh_pending = false
    self._home_rebuild_at = 0
    self._hero_refresh_pending = nil
    self._shelf_books = nil
    self._silent_order_running = false
    self._silent_order_again = false
    self._silent_order_fails = 0
    local cover = shared and shared.services and shared.services.cover; if self.cover_cache and type(self.cover_cache.clearAllFailed) == "function" then Safe.safe(function() self.cover_cache:clearAllFailed() end) end
    if cover and cover._stopCoverRetryLoop then
        Safe.safe(function() cover._stopCoverRetryLoop(self) end)
    end
    local ob = shared and shared.services and shared.services.open_book
    if ob and type(ob.clearCloudProgress) == "function" then
        Safe.safe(function() ob.clearCloudProgress(self, "account_reset") end)
    end
    local ro = shared and shared.services and shared.services.reader_close
    if ro and type(ro._clearProgressUpload) == "function" then
        Safe.safe(function() ro._clearProgressUpload(self) end)
    end
    if self.chapter_cache and type(self.chapter_cache.clearAll) == "function" then
        Safe.safe(function() self.chapter_cache:clearAll() end)
    end
    local co = shared and shared.services and shared.services.comic_open
    if co and type(co.clearAllCache) == "function" then
        Safe.safe(function() co.clearAllCache() end)
    end
    if shared and shared.hooks and type(shared.hooks.call) == "function" then
        Safe.safe(function() shared.hooks:call("cancelComicPrefetch", "account_reset") end)
    end
end
local function clear_old_shelf_on_fail(self, shelf_needs_clear, shared)
    if not shelf_needs_clear then return end
    reset_account_cache(self, shared)
    local home = shared and shared.services and shared.services.home
    if home and home.showEmptyHome and home.liveView and home.liveView(self)
        and not self._opening_book and not shared.session:get("open_path") then
        Safe.safe(function() home.showEmptyHome(self) end)
    end
end
local M, Repaint, ProgressToast = {}
-- 0.8.128：失败详情去掉客户端拼接的「登录失败:」前缀，避免错误卡正文重复。
local function strip_error_prefix(text)
    return (tostring(text or ""):gsub("^%s*登录失败%s*:%s*", ""):gsub("^%s*登录失败%s*：%s*", ""))
end
-- 0.8.129：区分凭据错误与网络/后端不可用，避免断网/超时被误记为密码错误。
local function login_error_is_auth_failure(err)
    local s = tostring(err or "")
    if s == "" then return false end
    if s:find("网络错误", 1, true) or s:find("HTTP GET 失败", 1, true) or s:find("HTTP POST 失败", 1, true)
        or s:find("连接超时", 1, true) or s:find("超时", 1, true) or s:find("连接被拒", 1, true)
        or s:find("无法启动登录进程", 1, true) or s:find("登录任务启动失败", 1, true)
        or s:find("请求进程无响应", 1, true) or s == "decode" then
        return false
    end
    local code = s:match("后端返回%s*(%d%d%d)")
    if code == "401" or code == "403" then return true end
    if s:find("用户名或密码", 1, true) or s:find("密码错误", 1, true) or s:find("账号不存在", 1, true)
        or s:find("用户不存在", 1, true) or s:find("认证失败", 1, true) or s:find("未授权", 1, true)
        or s:find("Unauthorized", 1, true) or s:find("unauthorized", 1, true)
        or s:find("Invalid credentials", 1, true) or s:find("invalid credentials", 1, true) then
        return true
    end
    return false
end
function M.set_ui(d) Repaint, ProgressToast = (d and d.repaint) or Repaint, (d and d.progress_toast) or ProgressToast end
local function detach_switching_cleanup(self, expected_seq, shared)
    if expected_seq ~= nil and self._auth_switch_seq ~= expected_seq then return end
    local entry = self._auth_switch_cleanup; if not entry then return end
    self._auth_switch_cleanup, self._auth_switch_seq = nil, nil
    local LC = shared and shared.services and shared.services.lifecycle
    if LC and type(LC.remove_cleanup) == "function" then LC.remove_cleanup(entry) end
end
local function login_lifecycle(shared)
    local LC = shared and shared.services and shared.services.lifecycle
    if not LC then LC = package.loaded["xread.core.lifecycle"] end
    return LC
end
local function cleanup_login_waiters(shared, self, list, cancelled, call_on_cancel, reason)
    local metas = self._login_waiter_meta
    for _i, fn in ipairs(list or {}) do
        local meta = metas and metas[fn]
        if meta then
            if meta.cleanup then
                local LC = login_lifecycle(shared)
                if LC and type(LC.remove_cleanup) == "function" then LC.remove_cleanup(meta.cleanup) end
                meta.cleanup = nil
            end
            if cancelled then meta.cancelled = true end
            if call_on_cancel and type(meta.on_cancel) == "function" then
                Safe.safe(meta.on_cancel, reason or "cancelled")
            end
            if metas then metas[fn] = nil end
        end
    end
end
local function ensure_login_async(api, ctx, self, on_done, opts)
    opts = opts or {}
    local LC = login_lifecycle(ctx.SHARED)
    local caller_scope, scope_explicit
    if LC and type(LC.resolve) == "function" then
        if opts.scope ~= nil then
            caller_scope, scope_explicit = LC.resolve(opts.scope), true
        else
            local current = type(LC.current) == "function"
                and (LC.current("home") or LC.current("book")) or nil
            caller_scope = current or (type(LC.app) == "function" and LC.app()) or nil
        end
    end
    if scope_explicit and not caller_scope then
        if type(on_done) == "function" then Safe.safe(on_done, false, "已取消登录") end
        return false
    end
    local waiter = { cancelled = false, on_cancel = opts.on_cancel }
    local cancel_handle = type(opts.cancel_handle) == "table" and opts.cancel_handle or nil
    if cancel_handle then cancel_handle.cancel = function() end end
    local cb = function(...) if waiter.cancelled then return end; if type(on_done) == "function" then Safe.safe(on_done, ...) end end
    local auth_seq = tonumber(self._auth_seq) or 0
    local user = tostring(ctx.SHARED.services.settings_log.getSetting(self, "username", "") or "")
    local pass = tostring(ctx.SHARED.services.settings_log.getSetting(self, "password", "") or "")
    local address = tostring(ctx.SHARED.services.settings_log.getSetting(self, "address", "") or "")
    local token_valid = self.client.accessToken ~= nil
        and self._token_addr == address and self._token_user == user
    self.client.username = user
    self.client.password = pass
    if token_valid then cb(true) return true end
    if self.client.accessToken ~= nil then
        self.client.accessToken, self.client.secureKey, self.client.userNS = nil, nil, nil
        Safe.safe(function() api._clearAuthState(self) end)
    end
    if user == "" or pass == "" then
        cb(false, _("请先在菜单中填写后端地址与账号密码"))
        ctx.SHARED.services.feedback.showInfo(self, _("请先在菜单中填写后端地址与账号密码"))
        return false
    end
    self.client.address = address
    self._login_pending = self._login_pending or {}
    self._login_waiter_meta = self._login_waiter_meta or {}
    self._login_waiter_meta[cb] = waiter
    if caller_scope and LC and type(LC.add_cleanup) == "function" then
        waiter.cleanup = LC.add_cleanup(caller_scope, function()
            waiter.cleanup = nil
            waiter.cancelled = true
            if self._login_waiter_meta then self._login_waiter_meta[cb] = nil end
            local list = self._login_pending or {}
            for i = #list, 1, -1 do if list[i] == cb then table.remove(list, i) end end
            if type(waiter.on_cancel) == "function" then Safe.safe(waiter.on_cancel, "scope_cancelled") end
        end)
    end
    if cancel_handle then
        cancel_handle.cancel = function()
            if waiter.cancelled then return end
            waiter.cancelled = true
            if waiter.cleanup and LC and type(LC.remove_cleanup) == "function" then
                Safe.safe(LC.remove_cleanup, waiter.cleanup)
            end
            waiter.cleanup = nil
            if self._login_waiter_meta then self._login_waiter_meta[cb] = nil end
            local list = self._login_pending or {}
            for i = #list, 1, -1 do if list[i] == cb then table.remove(list, i) end end
        end
    end
    self._login_pending[#self._login_pending + 1] = cb
    if self._login_running then return true end
    self._login_running = true
    self._login_seq = (tonumber(self._login_seq) or 0) + 1
    local login_seq = self._login_seq
    if not api.asyncEnabled("login") then
        local list = self._login_pending or {}
        self._login_pending = {}
        local ok2 = api.ensureLogin(self)
        self._login_running = false
        cleanup_login_waiters(ctx.SHARED, self, list, false, false)
        for _i, fn in ipairs(list) do Safe.safe(fn, ok2) end
        return ok2
    end
    local app_scope = LC and ((type(LC.app) == "function" and LC.app())
        or (type(LC.current) == "function" and LC.current("app"))) or nil
    local login_scope
    if LC and app_scope and type(LC.task) == "function" then
        login_scope = LC.task("backend.login." .. tostring(login_seq), app_scope)
    end
    if not login_scope then login_scope = app_scope or opts.scope end
    local login_scope_closed = false
    local function close_login_scope()
        if login_scope_closed then return end
        login_scope_closed = true
        local s = login_scope
        login_scope = nil
        if LC and s and type(LC.close) == "function"
            and (type(LC.alive) ~= "function" or LC.alive(s)) then
            LC.close(s, "login_done")
        end
    end
    local function finish(ok, data_or_err)
        if self._login_seq ~= login_seq then return end
        if (tonumber(self._auth_seq) or 0) ~= auth_seq then
            self._login_running = false
            self._login_cancel = nil
            local stale_list = self._login_pending or {}
            self._login_pending = {}
            cleanup_login_waiters(ctx.SHARED, self, stale_list, false, false)
            for _i, fn in ipairs(stale_list) do Safe.safe(fn, false, "登录已取消：凭据已变更") end
            close_login_scope()
            return
        end
        self._login_running = false
        self._login_cancel = nil
        local list = self._login_pending or {}
        self._login_pending = {}
        cleanup_login_waiters(ctx.SHARED, self, list, false, false)
        if ok then
            local data = type(data_or_err) == "table" and data_or_err or {}
            self.client.accessToken = data.token or data.accessToken
            self.client.secureKey = data.secureKey
            self.client.userNS = data.userNS
            self._token_addr, self._token_user = address, user
            self._auth_invalid = nil
            Safe.safe(function() api._persistAuthState(self) end)
            api.clearBackendDown(self)
            api.pushConnStatus(self, true); if self.cover_cache and type(self.cover_cache.clearAllFailed) == "function" then Safe.safe(function() self.cover_cache:clearAllFailed() end) end
            for _i, fn in ipairs(list) do Safe.safe(fn, true, data_or_err) end
        else
            local err_s = tostring(data_or_err or "")
            local body, hint = ctx.readable_error_parts(err_s)
            local msg = body ~= "" and body or _("登录失败，请检查用户名或密码")
            local cancelled = err_s == "已取消登录"
            if not cancelled then
                self._auth_invalid = login_error_is_auth_failure(err_s) == true
            end
            -- 先通知等待方收起登录等待卡，再弹失败提示，避免被 sticky 等待卡挡住。
            for _i, fn in ipairs(list) do Safe.safe(fn, false, data_or_err) end
            if not cancelled then
                if self._auth_invalid then
                    api.pushConnStatus(self, false, _("未登录"))
                elseif ctx.local_network_down(err_s) then
                    api.pushConnStatus(self, false, ctx.local_off_text())
                else
                    api.pushConnStatus(self, false)
                end
                if #list > 0 then
                    ctx.SHARED.services.feedback.showInfo(self, { title = _("登录失败"),
                        msg = msg, note = hint })
                end
            end
        end
        close_login_scope()
    end
    local function cancel_pending()
        if self._login_seq ~= login_seq then return end; self._login_running = false; self._login_cancel = nil
        local list = self._login_pending or {}; self._login_pending = {}
        cleanup_login_waiters(ctx.SHARED, self, list, false, true, "cancelled")
        for _i, fn in ipairs(list) do Safe.safe(fn, false, "已取消登录") end
        close_login_scope()
    end
    local login_async = ctx.SHARED and ctx.SHARED.hooks and ctx.SHARED.hooks:get("loginAsync")
    if type(login_async) == "function" then
        self._login_cancel = close_login_scope
        login_async(self, address, user, pass, function(ok, data_or_err) finish(ok, data_or_err) end,
            { scope = login_scope, timeout = opts.timeout, on_scope_cancel = cancel_pending })
        return true
    end
    local task, task_err = api.clientTask(self, "backend.login", function(c)
        local r = c:login(user, pass)
        local d = type(r) == "table" and (r.data or r) or nil
        if type(d) == "table" and (d.accessToken or d.token) then
            return { token = d.accessToken or d.token, secureKey = d.secureKey or c.secureKey, userNS = d.userNS or c.userNS }
        end
        return nil, (type(r) == "table" and (r.errorMsg or r.message)) or "登录失败"
    end, function(ok, data, err)
        finish(ok, ok and data or err)
    end, { timeout = opts.timeout or 15, scope = login_scope })
    if type(task) ~= "table" then
        if task_err ~= "unavailable" then
            finish(false, tostring(task_err or "登录任务启动失败"))
            return false
        end
        self._login_cancel = function() close_login_scope() end
        return true
    end
    self._login_cancel = function()
        if type(task.cancel) == "function" then Safe.safe(task.cancel) end
        close_login_scope()
    end
    return true
end
function M.setup(env)
    local XRead = env.XRead; local api = {}
    local BackendProbe = env.BackendProbe
    local SHARED = env.SHARED; SHARED.services.backend = api
    local MessageBox = env.MessageBox
    local readable_error = env.readable_error
    local readable_error_parts = env.readable_error_parts
    local ActivityStatus = env.ActivityStatus
    local now_ms = env.now_ms
local BackendProbe = require("xread.net.backend_probe")
local Timer = require("xread.core.timer")
local BACKEND_DOWN_COOLDOWN = 25
function api.backendAddress(self)
    local s = tostring(SHARED.services.settings_log.getSetting(self, "address", "") or ""):gsub("%s", "")
    s = s:gsub("#.*$", ""):gsub("/+$", "")
    return s
end
local function display_address(addr)
    local s = tostring(addr or ""):gsub("^%s+", ""):gsub("%s+$", "")
    s = s:gsub("#.*$", "")                    -- 0.7.13：#/ 是前端路由，别拿来当地址显示
    s = s:gsub("^%a[%w+.-]*://", ""):gsub("/+$", "")
    return s ~= "" and s or _("未设置")
end
M.display_address = display_address
local function backendDownReason(self)
    local down = self._backend_down
    if type(down) ~= "table" then return nil end
    if os.time() - (tonumber(down.at) or 0) >= BACKEND_DOWN_COOLDOWN then
        self._backend_down = nil
        return nil
    end
    return tostring(down.reason or "")
end
function api.clearBackendDown(self)
    self._backend_down = nil
    self._local_net_down = false
end
api.currentAuthEpoch = current_auth_epoch
api.isAuthEpoch = auth_epoch_is
function api.markBackendDown(self, reason)
    self._backend_down = { at = os.time(), reason = tostring(reason or "") }
end
function api.pushConnStatus(self, ready, text)
    if ready == nil then
        self._health_ok = nil
    else
        self._health_ok = ready and true or false
    end
    Safe.safe(function()
        if ready == nil then
            ActivityStatus.setConnecting()
        elseif text and text ~= "" then
            ActivityStatus.setBase(text, ready)
        else
            ActivityStatus.setBase(ActivityStatus.statusText(ready), ready)
        end
    end)
end
local function is_local_network_down(reason)
    return BackendProbe and BackendProbe.is_local_net_error
        and BackendProbe.is_local_net_error(reason) == true
end
local function local_off_text()
    if ActivityStatus and ActivityStatus.statusLocalOff then
        return ActivityStatus.statusLocalOff()
    end
    return _("未联网")
end
function api.refreshConnStatus(self, reason, on_done, keep_connecting)
    local addr = api.backendAddress(self)
    local seq = (self._conn_seq or 0) + 1
    self._conn_seq = seq
    if self._auth_switching then
        self._conn_pending = nil
        api.pushConnStatus(self, nil)
        return
    end
    if addr == "" then
        self._conn_pending = nil
        return
    end
    self._conn_pending = seq
    api.pushConnStatus(self, nil)
    BackendProbe.check(addr, 2.5, function(ok, why)
        if self._conn_seq ~= seq then return end
        if self._auth_switching then
            self._conn_pending = nil
            api.pushConnStatus(self, nil)
            return
        end
        self._conn_pending = nil
        if api.backendAddress(self) ~= addr then return end
        local local_down = (not ok) and is_local_network_down(why) or false
        self._local_net_down = local_down
        if ok then
            api.clearBackendDown(self)
            if self._auth_invalid then
                api.pushConnStatus(self, false, _("未登录"))
            else
                api.pushConnStatus(self, true)
            end
        elseif not keep_connecting then
            if local_down then
                api.pushConnStatus(self, false, local_off_text())
            else
                api.pushConnStatus(self, false)
            end
        end
        Safe.safe(function()
            require("xread.core.plog").dlog("conn_status",
                "refresh reason=%s addr=%s ok=%s%s", tostring(reason), addr, tostring(ok),
                local_down and " local=1" or "")
        end)
        if type(on_done) == "function" then Safe.safe(on_done, ok, why) end
    end, Timer.app_scope())
end
function api.flushConnStatus(self, reason)
    if ActivityStatus and ActivityStatus.refresh then
        Safe.safe(ActivityStatus.refresh)
    end
    if self._auth_switching then
        api.pushConnStatus(self, nil)
        return
    end
    if self._auth_invalid then
        api.pushConnStatus(self, false, _("未登录"))
        return
    end
    if self._health_ok ~= true and not self._conn_pending then
        api.refreshConnStatus(self, reason or "page_close")
    end
end
function api.showBackendIssue(self, opts)
    opts = opts or {}
    local msg, note = opts.msg, opts.note
    if not msg then
        local text = tostring(opts.text or "")
        local first, rest = text:match("^([^\n]*)\n(.*)$")
        msg = first or text
        if not note and rest and rest ~= "" then note = rest end
    end
    if note then note = readable_error(note) end
    MessageBox.confirm{
        title = opts.title or _("服务异常"),
        msg = msg,
        note = note,
        sticky = true,
        ok_text = opts.ok_text or _("修改"),
        callback = function(ok)
            if ok and not opts.no_settings then SHARED.services.server.showServerManage(self) end
        end,
    }
end
local function notifyLocalNetDown(self, reason, silent)
    api.clearBackendDown(self)
    self._local_net_down = true
    api.pushConnStatus(self, false, local_off_text())
    logger.warn("xread local network unreachable:", api.backendAddress(self), tostring(reason))
    if Autotest.enabled() then
        Autotest.log("local_net_down " .. tostring(reason))
    end
    if not silent then
        api.showBackendIssue(self, {
            title = _("本机网络不可达"),
            msg = _("当前无法访问局域网"),
            note = _("Wi-Fi 可能尚未就绪或已断开，稍后会自动重试；后端服务可能正常。"),
            ok_text = _("知道了"),
            no_settings = true,
        })
    end
end
local function notifyBackendDown(self, reason, silent)
    api.markBackendDown(self, reason)
    self._local_net_down = false
    api.pushConnStatus(self, false)
    local msg = T(_("连不上 %1"), display_address(api.backendAddress(self)))
    local note = T(_("%1，点「修改」改地址。"), readable_error(reason))
    logger.warn("xread backend unreachable:", api.backendAddress(self), tostring(reason))
    if Autotest.enabled() then
        Autotest.log("backend_down " .. tostring(reason))
    end
    if not silent then
        api.showBackendIssue(self, { title = _("服务异常"), msg = msg, note = note })
    end
end
local function showConnectingToast(self, addr)
    if Autotest.enabled() then
        Autotest.log("connecting_toast addr=" .. display_address(addr))
    end
    local prev = self._connecting_box
    if prev then Safe.safe(function() prev:close() end) end
    local box
    box = MessageBox.show{
        title = _("操作提示"),
        msg = display_address(addr),
        status_line = _("连接中"),
        dismissable = false,
        sticky = true,
        timeout = 15,
        buttons = { { text = _("知道了"), bold = true } },
        on_close = function()
            if self._connecting_box == box then self._connecting_box = nil end
        end,
    }
    if box then self._connecting_box = box end
    return box
end
local function hideConnectingToast(self, expect)
    local box = self._connecting_box
    if expect ~= nil and box ~= expect then return end
    self._connecting_box = nil
    if not box then return end
    Safe.safe(function() box:close() end)
    Safe.safe(function() Repaint.commit() end)
end
function api.notifyBackendSoftDownOnce(self)
    if self._home_soft_down_notified then return end
    local cached = self.meta_cache:getShelf(nil)
    if not cached or #cached == 0 then return end
    self._home_soft_down_notified = true
    api.showBackendIssue(self, {
        title = _("服务异常"),
        text = _("当前显示的是缓存书架，请检查后端服务是否正常。"),
    })
    if Autotest.enabled() then Autotest.log("soft_backend_down") end
end
function api.withBackend(self, fn, opts)
    opts = opts or {}
    local addr = api.backendAddress(self)
    if addr == "" or addr:match("^%s*$") then
        if not opts.quiet then
            api.showBackendIssue(self, {
                title = _("还没有设置后端地址"),
                text = _("现在显示的是本地缓存，点「修改」填写 IP 和端口。"),
            })
        end
        return false
    end
    local cooling = backendDownReason(self)
    if cooling and not opts.force then
        notifyBackendDown(self, cooling, opts.quiet == true)
        if type(opts.on_fail) == "function" then Safe.safe(opts.on_fail, cooling) end; return false
    end
    local seq = tonumber(self._conn_seq) or 0
    local connecting_box
    if opts.connecting then connecting_box = showConnectingToast(self, addr) end
    BackendProbe.check(addr, opts.timeout, function(ok, reason)
        if api.backendAddress(self) ~= addr or (tonumber(self._conn_seq) or 0) ~= seq then
            if connecting_box then hideConnectingToast(self, connecting_box) end
            if type(opts.on_fail) == "function" then Safe.safe(opts.on_fail, "地址或连接已变更") end
            return
        end
        if connecting_box then hideConnectingToast(self, connecting_box) end
        if not ok then
            if is_local_network_down(reason) then
                if not opts.quiet then
                    notifyLocalNetDown(self, reason)
                else
                    api.clearBackendDown(self)
                    self._local_net_down = true
                    api.pushConnStatus(self, false, local_off_text())
                end
            else
                if not opts.quiet then notifyBackendDown(self, reason) end
                self._local_net_down = false
                api.pushConnStatus(self, false)
            end
            if type(opts.on_fail) == "function" then
                Safe.safe(opts.on_fail, reason)
            end
            return
        end
        api.clearBackendDown(self)
        api.pushConnStatus(self, true)
        local ok_fn, err_id, err_text = Safe.safe(fn)
        if not ok_fn then
            logger.warn("xread guarded task failed:", tostring(err_id), tostring(err_text))
            local body, hint = readable_error_parts(tostring(err_text or err_id))
            SHARED.services.feedback.showInfo(self, { title = _("失败"), msg = body, note = hint })
            if type(opts.on_fail) == "function" then
                Safe.safe(opts.on_fail, err_id)
            end
        end
    end, Timer.app_scope())
    return true
end
function api._backendUsable(self)
    return backendDownReason(self) == nil
end
function api.runQuiet(self, fn)
    Trapper:wrap(function()
        local ok, err, err_text = Safe.safe(fn)
        Trapper:clear()   -- 清掉任务中可能弹出的进度框，避免残留遮挡
        if not ok then
            Safe.safe(function() ProgressToast.close() end)
            logger.warn("xread quiet task error:", tostring(err), tostring(err_text))
            local msg = tostring(err_text or err)
            if msg:find("后端返回", 1, true) then
                msg = msg:match("(后端返回[^|]+)") or msg
            end
            local body, hint = readable_error_parts(msg)
            SHARED.services.feedback.showInfo(self, { title = _("失败"), msg = body, note = hint })
        end
    end)
end
local AUTH_STATE_KEY = "auth_state"
function api._persistAuthState(self)
    local c = self.client
    if not c or not c.accessToken then return end
    local rec = {
        token = c.accessToken,
        secureKey = c.secureKey,
        userNS = c.userNS,
        address = tostring(c.address or ""),
        username = tostring(c.username or SHARED.services.settings_log.getSetting(self, "username", "") or ""),
    }
    SHARED.services.settings_log.saveSetting(self, AUTH_STATE_KEY, rec)
end
function api._restoreAuthState(self)
    local rec = SHARED.services.settings_log.getSetting(self, AUTH_STATE_KEY)
    if type(rec) ~= "table" or not rec.token or rec.token == "" then return false end
    local address = tostring(SHARED.services.settings_log.getSetting(self, "address", "") or "")
    local user = tostring(SHARED.services.settings_log.getSetting(self, "username", "") or "")
    if tostring(rec.address or "") ~= address or tostring(rec.username or "") ~= user then
        return false
    end
    local c = self.client
    if not c then return false end
    c.accessToken = rec.token
    c.secureKey = rec.secureKey
    c.userNS = rec.userNS
    c.username = user
    c.password = tostring(SHARED.services.settings_log.getSetting(self, "password", "") or "")
    self._token_addr = address
    self._token_user = user
    return true
end
function api._clearAuthState(self)
    self.settings:delSetting(AUTH_STATE_KEY)
    self.settings:flush()
end
function api.ensureLogin(self)
    local user = SHARED.services.settings_log.getSetting(self, "username", "")
    local pass = SHARED.services.settings_log.getSetting(self, "password", "")
    local address = tostring(SHARED.services.settings_log.getSetting(self, "address", "") or "")
    local token_valid = self.client.accessToken ~= nil
        and self._token_addr == address
        and self._token_user == tostring(user)
    self.client.username = tostring(user)
    self.client.password = tostring(pass)
    if token_valid then return true end
    if self.client.accessToken ~= nil then
        self.client.accessToken = nil
        self.client.secureKey = nil
        self.client.userNS = nil
        Safe.safe(function() api._clearAuthState(self) end)
    end
    if user == "" or pass == "" then
        SHARED.services.feedback.showInfo(self, _("请先在菜单中填写后端地址与账号密码"))
        return false
    end
    self.client.address = address
    local ok, err_id, err_text = Safe.safe(function() self.client:login(user, pass) end)
    if not ok then
        local err_s = tostring(err_text or err_id)
        if login_error_is_auth_failure(err_s) then
            self._auth_invalid = true
            api.pushConnStatus(self, false, _("未登录"))
        else
            self._auth_invalid = nil
        end
        local body, hint = readable_error_parts(err_s)
        SHARED.services.feedback.showInfo(self, { title = _("登录失败"), msg = body, note = hint })
        return false
    end
    self._token_addr = address
    self._token_user = tostring(user)
    self._auth_invalid = nil
    return true
end
api.asyncStats = { n = 0, max_ms = 0, total_ms = 0 }
function api.asyncEnabled(name)
    return os.getenv("XREAD_ASYNC_" .. tostring(name or ""):upper()) ~= "0"
end
function api.clientTask(self, tag, fn, on_done, opts)
    local sub = SHARED.services and SHARED.services.subproc
    if not sub or type(sub.client_task) ~= "function" then
        if type(on_done) == "function" then
            Timer.next_tick(function() Safe.safe(on_done, false, nil, "当前环境不支持后台任务") end, Timer.app_scope())
        end
        return nil, "unavailable"
    end
    if opts and opts.rollout and not api.asyncEnabled(opts.rollout) then return nil, "disabled" end
    local t0 = now_ms()
    local function wrapped(ok, data, err)
        local ms = math.floor(now_ms() - t0 + 0.5)
        local st = api.asyncStats
        st.n = st.n + 1; st.total_ms = st.total_ms + ms
        if ms > st.max_ms then st.max_ms = ms end
        Safe.safe(function() Plog.dlog("async_task", "tag=%s ok=%s ms=%d max=%d", tostring(tag), tostring(ok), ms, st.max_ms) end)
        if type(on_done) == "function" then Safe.safe(on_done, ok, data, err) end
    end
    local task, err = sub.client_task(self, tag, fn, wrapped, opts)
    if not task and err == "unavailable" and type(on_done) == "function" then
        Timer.next_tick(function() Safe.safe(on_done, false, nil, "当前环境不支持后台任务") end, Timer.app_scope())
    end
    return task, err
end
    local login_ctx = { SHARED = SHARED, readable_error_parts = readable_error_parts,
        local_network_down = is_local_network_down, local_off_text = local_off_text }
    function api.ensureLoginAsync(self, on_done, opts)
        return ensure_login_async(api, login_ctx, self, on_done, opts)
    end
function api.cancelLogin(self)
    self._login_seq = (tonumber(self._login_seq) or 0) + 1
    self._login_running = false
    local cancel = self._login_cancel
    self._login_cancel = nil
    if type(cancel) == "function" then Safe.safe(cancel) end
    local list = self._login_pending or {}
    self._login_pending = {}
    cleanup_login_waiters(SHARED, self, list, false, true, "cancelled")
    for _i, fn in ipairs(list) do Safe.safe(fn, false, "已取消登录") end
end
function api._syncCredentials(self, old_username, old_password, old_address, defer_login)
    local username = tostring(SHARED.services.settings_log.getSetting(self, "username", "") or "")
    local password = tostring(SHARED.services.settings_log.getSetting(self, "password", "") or "")
    local address = tostring(SHARED.services.settings_log.getSetting(self, "address", "") or "")
    local changed = username ~= tostring(old_username or "")
        or password ~= tostring(old_password or "")
        or address ~= tostring(old_address or "")
    if not changed then return end
    api.cancelLogin(self); detach_switching_cleanup(self, nil, SHARED)
    local seq = (tonumber(self._auth_seq) or 0) + 1
    self._auth_seq = seq
    self._conn_seq, self._conn_pending = (tonumber(self._conn_seq) or 0) + 1, nil
    self._auth_switching, self._auth_invalid = true, nil
    self.client.address, self.client.username, self.client.password = address, username, password
    self.client.accessToken, self.client.secureKey, self.client.userNS = nil, nil, nil
    self._token_addr, self._token_user = nil, nil
    api.clearBackendDown(self)
    api.pushConnStatus(self, nil)
    Safe.safe(function() api._clearAuthState(self) end)
    local shelf_needs_clear = username ~= tostring(old_username or "") or address ~= tostring(old_address or "")
    local function still_current()
        if self._auth_seq ~= seq then return false end
        if tostring(self.client.address or "") ~= address then return false end
        if tostring(SHARED.services.settings_log.getSetting(self, "address", "") or "") ~= address then return false end
        if tostring(SHARED.services.settings_log.getSetting(self, "username", "") or "") ~= username then return false end
        if tostring(SHARED.services.settings_log.getSetting(self, "password", "") or "") ~= password then return false end
        return true
    end
    local function clearSwitching(cancelled) detach_switching_cleanup(self, seq, SHARED); if self._auth_seq ~= seq then return end
        self._auth_switching = nil
        if cancelled == "scope_cancelled" then self._auth_invalid = true; api.pushConnStatus(self, false, _("未登录")) end
    end
    local function doLogin()
        if not still_current() then return end
        local login_async = SHARED and SHARED.hooks and SHARED.hooks:get("loginAsync")
        local function on_login(ok, data_or_err)
            if not still_current() then return end
            if not ok then
                local err_s = tostring(data_or_err or "")
                if err_s == "已取消登录" then clearSwitching("scope_cancelled") return end
                clear_old_shelf_on_fail(self, shelf_needs_clear, SHARED)
                local body, hint = readable_error_parts(err_s)
                body = strip_error_prefix(body)
                if login_error_is_auth_failure(err_s) then
                    self._auth_invalid = true
                    clearSwitching()
                    -- 0.8.128：原这里调用了未定义的 strip_error_prefix 导致失败回调中断、静默无提示。
                    SHARED.services.feedback.showInfo(self, {
                        title = _("登录失败"),
                        msg = _("账号已保存，登录失败，请检查用户名或密码"),
                        note = (body ~= "" and body) or hint or nil,
                    })
                    api.pushConnStatus(self, false, _("未登录"))
                else
                    self._auth_invalid = nil
                    clearSwitching()
                    local local_down = is_local_network_down(err_s) or is_local_network_down(body) or is_local_network_down(hint or "")
                    SHARED.services.feedback.showInfo(self, {
                        title = _("登录失败"),
                        msg = _("无法连接后端，请检查网络或服务"),
                        note = (body ~= "" and body) or hint or nil,
                    })
                    if local_down then
                        api.pushConnStatus(self, false, local_off_text())
                    else
                        api.pushConnStatus(self, false)
                    end
                end
                return
            end
            local data = type(data_or_err) == "table" and data_or_err or {}
            self._auth_invalid = nil
            self.client.accessToken = data.token or data.accessToken; self.client.secureKey = data.secureKey; self.client.userNS = data.userNS
            self._token_addr, self._token_user = address, username
            Safe.safe(function() api._persistAuthState(self) end)
            clearSwitching()
            self._conn_seq, self._conn_pending = (tonumber(self._conn_seq) or 0) + 1, nil
            api.clearBackendDown(self)
            api.pushConnStatus(self, true)
            if shelf_needs_clear then
                reset_account_cache(self, SHARED)
                local home = SHARED.services.home
                if home and home.showEmptyHome and home.liveView and home.liveView(self) and not self._opening_book and not SHARED.session:get("open_path") then Safe.safe(function() home.showEmptyHome(self) end) end
            end
            Timer.fire("net", 0.35, function()
                if not still_current() then return end
                local fetch = SHARED and SHARED.hooks and SHARED.hooks:get("fetchShelfAsync")
                if type(fetch) ~= "function" then return end
                fetch(self, function(ok_shelf, books)
                    if not still_current() then return end
                    if ok_shelf and type(books) == "table" then
                        if #books > 0 then
                            self.meta_cache:putShelf(books)
                        elseif shelf_needs_clear then
                            Safe.safe(function() self.meta_cache:clearShelf() end)
                        end
                    end
                    if SHARED.services.home and SHARED.services.home.refreshHomeIfOpen then
                        SHARED.services.home.refreshHomeIfOpen(self)
                    end
                end)
            end, Timer.app_scope())
        end
        if type(login_async) ~= "function" then
            Timer.next_tick(function() on_login(false, "无法启动登录进程") end, Timer.app_scope())
            return
        end
        local LC = SHARED.services and SHARED.services.lifecycle; local hscope = LC and LC.current and LC.current("home")
        local lscope = LC and ((type(LC.app) == "function" and LC.app()) or hscope) or nil
        if hscope and type(LC.add_cleanup) == "function" and lscope == hscope then LC.add_cleanup(hscope, clearSwitching) end
        if hscope and lscope == hscope and type(hscope._cleanups) == "table" then local t = hscope._cleanups[#hscope._cleanups]; if t and t.fn == clearSwitching then self._auth_switch_cleanup, self._auth_switch_seq = t, seq end end
        login_async(self, address, username, password, on_login, { scope = lscope, on_scope_cancel = clearSwitching })
    end
    if defer_login then
        Timer.fire("net", 0.3, function() Safe.safe(doLogin) end, Timer.app_scope())
    else
        doLogin()
    end
end
function api.testConnection(self, opts)
    opts = opts or {}
    local on_result = opts.on_result
    local quiet = opts.quiet == true
    local addr = display_address(api.backendAddress(self))
    local t0 = now_ms()
    local function report(ok, short, full, note)
        if type(on_result) == "function" then
            Safe.safe(on_result, ok, short, full, note)
        end
        if quiet then return end
        SHARED.services.feedback.showInfo(self, note and { msg = full, note = note } or full)
    end
    self._test_conn_seq = (tonumber(self._test_conn_seq) or 0) + 1
    local seq = self._test_conn_seq
    local done = false
    local prev = self._test_conn_task
    if type(prev) == "table" and type(prev.cancel) == "function" then prev.cancel() end
    self._test_conn_task = nil
    local function finish_health(ok, res, res_text)
        if done or self._test_conn_seq ~= seq then return end
        done = true
        self._test_conn_task = nil
        local ms = math.floor(now_ms() - t0 + 0.5)
        local good = ok and type(res) == "table" and res.isSuccess ~= false
        if good then
            logger.info("xread health ok", ms, "ms")
            Plog.dlog("test_conn", "OK addr=%s ms=%s", tostring(addr), tostring(ms))
            self._health_ok = true
            api.clearBackendDown(self)
            Safe.safe(function() ActivityStatus.setBase(ActivityStatus.statusText(true), true) end)
            report(true, T(_("已连接 · %1 ms"), tostring(ms)),
                T(_("已连接：%1（%2 ms）"), addr, tostring(ms)))
            if Autotest.enabled() then Autotest.log("health_ok") end
            return
        end
        local reason = not ok and tostring(res_text or res or "")
            or (type(res) == "table" and tostring(res.errorMsg or "")) or ""
        if reason == "" then reason = _("后端无响应") end
        reason = readable_error(reason)
        logger.warn("xread health failed:", reason)
        Plog.dlogw("test_conn", "FAIL addr=%s reason=%s", tostring(addr), tostring(reason))
        api.markBackendDown(self, reason)
        api.pushConnStatus(self, false)
        report(false,
            T(_("连接失败：%1"), reason),
            T(_("连接失败：%1"), addr), reason)
    end
    local started = api.withBackend(self, function()
        if done or self._test_conn_seq ~= seq then return end
        local task, ferr = api.clientTask(self, "backend.health", function(c)
            local r = c:health({ timeout = 3 })
            if type(r) == "table" then return { isSuccess = r.isSuccess, errorMsg = r.errorMsg } end; return nil
        end, finish_health, { timeout = 4.5, interval = 0.12, timeout_reason = "后端无响应" })
        if type(task) == "table" then self._test_conn_task = task
        elseif ferr ~= "unavailable" and not done then finish_health(false, nil, tostring(ferr or "启动检测失败")) end
    end, { force = true, timeout = 2.5, connecting = not quiet, quiet = true,
           on_fail = function(reason)
               local why = readable_error(tostring(reason))
               report(false, T(_("连接失败：%1"), why), T(_("连接失败：%1"), addr), why)
           end })
    if started == false then report(false, T(_("连接失败：%1"), _("未设置后端地址")), _("还没有设置后端地址")) end
end
end
return M
