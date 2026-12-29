local logger = require("logger"); local _ = require("gettext"); local T = require("ffi/util").template
local UIManager = require("ui/uimanager")
local M = {}
local Safe, Err, Autotest, Subproc, Json, ProgressToast, MessageBox, Repaint, WallClock, SHARED
function M.setup(deps)
    deps = deps or {}; Safe, Err, Autotest, Subproc, Json = deps.Safe, deps.Err, deps.Autotest, deps.Subproc, deps.Json
    ProgressToast, MessageBox, Repaint, WallClock, SHARED = deps.ProgressToast, deps.MessageBox, deps.Repaint, deps.WallClock, deps.SHARED
    return M
end
local function norm_time(v) v = tonumber(v) or 0; return (v > 0 and v < 1e12) and v * 1000 or v end
local function now_ms() return os.time() * 1000 end
local function home_scope()
    local LC = SHARED and SHARED.services and SHARED.services.lifecycle; if not LC or type(LC.current) ~= "function" then return nil end
    local scope = LC.current("home"); if scope and (type(LC.alive) ~= "function" or LC.alive(scope)) then return scope, LC end
end
local function bind_home_cleanup(_, fn)
    local scope, LC = home_scope(); local entry
    if scope and type(LC.add_cleanup) == "function" then entry = LC.add_cleanup(scope, fn) end
    return scope, entry
end
local function task_scope(preferred)
    local LC = SHARED and SHARED.services and SHARED.services.lifecycle; if not LC then return nil, nil end
    if preferred ~= nil then return type(LC.resolve) == "function" and LC.resolve(preferred) or nil, LC end
    local s, lc = home_scope(); if s then return s, lc end
    local app = type(LC.app) == "function" and LC.app() or nil
    if app and (type(LC.alive) ~= "function" or LC.alive(app)) then return app, LC end
    return nil, LC
end
local function cloneClientForChild(src)
    if type(src) ~= "table" then return nil end
    local c = {}
    for k, v in pairs(src) do if type(v) ~= "function" and k ~= "auth_sink" and k ~= "_reauthorizing" then c[k] = v end end
    c.auth_sink = nil
    local mt = getmetatable(src); if mt then setmetatable(c, mt) end
    return c
end
local function orderUrls(books)
    local out = {}
    for _i, b in ipairs(books or {}) do
        local u = tostring(type(b) == "table" and (b.bookUrl or "") or "")
        if u ~= "" then out[#out + 1] = u end
    end
    return out
end
local function sameUrls(a, b)
    if #a ~= #b then return false end
    for i = 1, #a do if a[i] ~= b[i] then return false end end
    return true
end
local scheduleOrderIdle
local function runSilentOrderSync(self)
    if Subproc.in_child or Autotest.enabled() then return end
    local meta, client = self.meta_cache, self.client
    local auth_epoch = SHARED.services.backend.currentAuthEpoch(self)
    if not (meta and meta:orderDirty()) then self._silent_order_fails = 0 return end
    if self._silent_order_running then self._silent_order_again = true return end
    if not (client and client.accessToken) then return end
    local urls = orderUrls(meta:getShelf(nil))
    if #urls == 0 then meta:clearOrderDirty() return end
    local scope, LC = task_scope()
    if LC and not scope then return end
    self._silent_order_running = true
    self._silent_order_again = false
    logger.info("xread silent_order start n=" .. tostring(#urls))
    local path = Subproc.tmpPath("order", "json")
    local cleanup_entry
    if scope and LC and type(LC.add_cleanup) == "function" then
        cleanup_entry = LC.add_cleanup(scope, function() self._silent_order_running = false end)
    end
    local function finish(ok, data)
        if cleanup_entry then
            if LC and type(LC.remove_cleanup) == "function" then LC.remove_cleanup(cleanup_entry) end
            cleanup_entry = nil
        end
        self._scheduleIdle("home.silent_order_apply", function()
        self._silent_order_running = false
        if not SHARED.services.backend.isAuthEpoch(self, auth_epoch) then
            self._silent_order_again = false
            return
        end
        if ok and type(data) == "table" and type(data.books) == "table" and #data.books > 0 then
            self._silent_order_fails = 0
            Safe.safe(function()
                local current = meta:getShelf(nil) or {}
                -- 先合并（order_dirty 仍为 true，mergeShelf 以本地最近顺序为准），再清脏标记。
                -- 原来先 clearOrderDirty 会让 mergeShelf 回退到服务端顺序，本地置顶立即丢失。
                meta:putShelf(meta:mergeShelf(data.books, current) or data.books)
                if sameUrls(orderUrls(current), urls) then meta:clearOrderDirty() end
            end)
            logger.info("xread silent_order ok dirty=" .. tostring(meta:orderDirty()))
            if meta:orderDirty() then self._silent_order_again = true end
            if self._silent_order_again then
                self._silent_order_again = false
                scheduleOrderIdle(self, 0.4)
            end
            return
        end
        self._silent_order_fails = (self._silent_order_fails or 0) + 1
        logger.warn("xread silent_order fail count=" .. tostring(self._silent_order_fails))
        if self._silent_order_again then
            self._silent_order_again = false
            scheduleOrderIdle(self, 0.4)
        elseif self._silent_order_fails <= 3 then
            scheduleOrderIdle(self, 4 * (2 ^ (self._silent_order_fails - 1)))
        end
        end, { quiet = 1.5, max_wait = 10, step = 0.3, first = 0.1 })
    end
    local pid = Subproc.start{ path = path, log_tag = "home.order", child = function()
        local ok, res = Err.safe("misc", "home.order.run", nil, function() return client:reorderBooks(urls) end)
        local ok_enc, text = Err.safe("misc", "home.order.enc", nil,
            function() return Json.encode({ ok = ok, data = ok and res or nil }) end)
        Subproc.writeAtomic(path, ok_enc and text or '{"ok":false}')
    end }
    if not pid then
        -- fork 不可用时不退回 UI 线程同步排序（会冻结整机），按失败交给退避重试。
        finish(false, "无法启动排序进程")
        return
    end
    Subproc.watch(pid, { scope = scope, path = path, interval = 0.2, first = 0.08, timeout = 18,
        timeout_reason = "连接超时", exit_reason = "请求进程无响应",
        on_result = function(text)
            local okd, res = Err.safe("misc", "home.order.dec", nil, function() return Json.decode(text) end)
            finish(okd and type(res) == "table" and res.ok == true, type(res) == "table" and res.data or nil)
        end,
        on_fail = function() finish(false, nil) end })
end
scheduleOrderIdle = function(self, first) self._scheduleIdle("home.silent_order", function() runSilentOrderSync(self) end, { quiet = 2.0, max_wait = 30, step = 0.5, first = tonumber(first) or 1.2 }) end
local function scheduleSilentOrderSync(self, delay)
    if Subproc.in_child or Autotest.enabled() or not self.meta_cache then return end
    self._silent_order_fails = 0
    logger.info("xread silent_order schedule delay=" .. tostring(delay or 1.2))
    scheduleOrderIdle(self, delay)
end
local function syncRemoteOrder(client, remote, local_books)
    local remote_order, remote_set = {}, {}
    for _, b in ipairs(remote or {}) do
        local u = tostring(type(b) == "table" and (b.bookUrl or "") or "")
        if u ~= "" and not remote_set[u] then
            remote_set[u] = true
            remote_order[#remote_order + 1] = u
        end
    end
    local local_order, local_seen = {}, {}
    for _, b in ipairs(local_books or {}) do
        local u = tostring(type(b) == "table" and (b.bookUrl or "") or "")
        if remote_set[u] and not local_seen[u] then
            local_seen[u] = true
            local_order[#local_order + 1] = u
        end
    end
    if #local_order == 0 or #local_order ~= #remote_order then return false, nil end
    local same = true; for i = 1, #remote_order do if local_order[i] ~= remote_order[i] then same = false break end end
    if same then return false, nil end
    local ok_ord, ord = Err.safe("misc", "home.sync.order", nil,
        function() return client:reorderBooks(local_order) end)
    if ok_ord and type(ord) == "table" and type(ord.books) == "table" and #ord.books > 0 then
        return true, ord.books
    end
    return false, nil
end
local function loginAsync(plugin, address, username, password, cb, opts)
    opts = opts or {}
    local done = false
    local scope, LC = task_scope(opts.scope)
    local cleanup_entry
    local function finish(ok, data)
        if done then return end; done = true
        if cleanup_entry then
            if LC and type(LC.remove_cleanup) == "function" then LC.remove_cleanup(cleanup_entry) end
            cleanup_entry = nil
        end
        Err.safe("misc", "home.login.cb", nil, function() cb(ok, data) end)
    end
    if LC and not scope then finish(false, "已取消登录") return end
    if scope and LC and type(LC.add_cleanup) == "function" then
        cleanup_entry = LC.add_cleanup(scope, function()
            cleanup_entry = nil
            if done then return end; done = true
            if type(opts.on_scope_cancel) == "function" then Err.safe("misc", "home.login.scope_cancel", nil, opts.on_scope_cancel, "scope_cancelled") end
        end)
    end
    local path = Subproc.tmpPath("login", "json")
    local pid = Subproc.start{ path = path, log_tag = "home.login", child = function()
        local ok, res, err_text = Err.safe("misc", "home.login.run", nil, function()
            local c = cloneClientForChild(plugin and plugin.client)
            if not c then error("客户端未初始化", 0) end
            c.address = tostring(address or "")
            c.username, c.password = username, password
            c.accessToken, c.secureKey, c.userNS = nil, nil, nil
            c:login(username, password)
            return { token = c.accessToken, secureKey = c.secureKey, userNS = c.userNS }
        end)
        local text
        if ok and type(res) == "table" then
            local ok_enc, enc = Err.safe("misc", "home.login.enc", nil, function() return Json.encode({ ok = true, token = res.token, secureKey = res.secureKey, userNS = res.userNS }) end)
            text = ok_enc and enc or '{"ok":false,"err":"encode"}'
        else
            local why = tostring(err_text or res or "登录失败"):gsub("[\r\n]+", " ")
            local ok_enc, enc = Err.safe("misc", "home.login.err", nil, function() return Json.encode({ ok = false, err = why }) end)
            text = ok_enc and enc or '{"ok":false,"err":"login"}'
        end
        Subproc.writeAtomic(path, text)
    end }
    if not pid then
        local lc = SHARED and SHARED.services and SHARED.services.lifecycle; local tick = lc and lc.next_tick
        if type(tick) == "function" then
            tick(function() finish(false, "无法启动登录进程") end, scope or (lc.app and lc.app()) or (lc.current and lc.current("app")))
        else finish(false, "无法启动登录进程") end
        return
    end
    Subproc.watch(pid, { scope = scope, path = path, interval = 0.15, first = 0.05, timeout = 13,
        timeout_reason = "连接超时", exit_reason = "请求进程无响应",
        on_result = function(text)
            local okd, res = Err.safe("misc", "home.login.dec", nil,
                function() return Json.decode(text) end)
            if okd and type(res) == "table" and res.ok then
                finish(true, { token = res.token, secureKey = res.secureKey, userNS = res.userNS })
            else
                finish(false, type(res) == "table" and tostring(res.err or "登录失败") or "decode")
            end
        end,
        on_fail = function(reason) finish(false, tostring(reason or "连接超时")) end })
end
local function fetchShelfAsync(plugin, cb)
    local client = plugin.client
    local scope, LC = task_scope()
    local path = Subproc.tmpPath("shelf", "json")
    local delivered = false
    local cleanup_entry
    local function deliver(ok, books)
        if delivered then return end; delivered = true
        if cleanup_entry then
            if LC and type(LC.remove_cleanup) == "function" then LC.remove_cleanup(cleanup_entry) end
            cleanup_entry = nil
        end
        Err.safe("misc", "home.shelf.cb", nil, function() cb(ok, books) end)
    end
    if LC and not scope then deliver(false, "无可用作用域") return end
    local pid = Subproc.start{ path = path, log_tag = "home.shelf", child = function()
        local ok, books = Err.safe("misc", "home.shelf.load", nil, function()
            local c = cloneClientForChild(client)
            if not c then error("客户端未初始化", 0) end
            return c:getBookshelf()
        end)
        local text = '{"ok":false}'
        if ok and type(books) == "table" then
            local ok_enc, enc = Err.safe("misc", "home.shelf.enc", nil, function() return Json.encode({ ok = true, books = books }) end)
            if ok_enc then text = enc end
        end
        Subproc.writeAtomic(path, text)
    end }
    if not pid then
        local lc = LC or (SHARED and SHARED.services and SHARED.services.lifecycle); local tick = lc and lc.next_tick
        if type(tick) == "function" then tick(function() deliver(false, "无法启动请求进程") end, scope or (lc.app and lc.app()) or (lc.current and lc.current("app")))
        else deliver(false, "无法启动请求进程") end
        return
    end
    if scope and LC and type(LC.add_cleanup) == "function" then
        cleanup_entry = LC.add_cleanup(scope, function() deliver(false, "left_scope") end)
    end
    Subproc.watch(pid, { scope = scope, path = path, interval = 0.15, first = 0.05, timeout = 15,
        timeout_reason = "连接超时", exit_reason = "请求进程无响应",
        on_result = function(text)
            local okd, res = Err.safe("misc", "home.shelf.dec", nil, function() return Json.decode(text) end)
            if okd and type(res) == "table" and res.ok then deliver(true, res.books)
            else deliver(false, type(res) == "table" and res.reason or "decode") end
        end,
        on_fail = function(reason) deliver(false, reason) end })
end
local function syncProgressAsync(plugin, local_books, no_push, cb, scope)
    local client = plugin.client
    local path = Subproc.tmpPath("sync", "json")
    local ppath = Subproc.tmpPath("syncp", "txt")
    scope = scope or home_scope(); local cleanup_entry
    if scope then
        local LC = SHARED and SHARED.services and SHARED.services.lifecycle
        if LC and type(LC.add_cleanup) == "function" then
            cleanup_entry = LC.add_cleanup(scope, function()
                cleanup_entry = nil
                Safe.safe(function() os.remove(ppath) end)
            end)
        end
    end
    local function compute()
        local ok_remote, remote = Err.safe("misc", "home.shelf.remote", nil,
            function() return client:getBookshelf() end)
        if not ok_remote or type(remote) ~= "table" then return { ok = false, why = "remote" } end
        local order_pushed, reordered_remote = syncRemoteOrder(client, remote, local_books)
        if reordered_remote then remote = reordered_remote end
        local remote_index, remote_by_url = {}, {}
        for _, b in ipairs(remote) do
            local u = tostring(b.bookUrl or "")
            remote_by_url[u] = b
            remote_index[u] = {
                index = tonumber(b.durChapterIndex) or 0, time = norm_time(b.durChapterTime) }
        end
        local failed, pushed, skipped_old = 0, 0, 0
        local total = #local_books
        for n, b in ipairs(local_books) do
            local fh = io.open(ppath, "a")
            if fh then fh:write(tostring(n), "/", tostring(total), "\n"); fh:close() end
            local key = tostring(b.bookUrl or b.name or "")
            local li = tonumber(b.durChapterIndex)
            local lt = norm_time(b.durChapterTime)
            local r = remote_index[key]
            local ri = r and r.index
            local rt = (r and r.time) or 0
            local newer = li ~= nil and (ri == nil or li > ri)
            if li ~= nil and r then
                if lt > 0 and rt > 0 then
                    newer = (lt > rt) or (lt == rt and li > ri)
                elseif lt > 0 then
                    newer = true
                end
            end
            if no_push then newer = false end
            if newer and lt > 0 and rt > 0 and lt < rt then
                newer = false
                skipped_old = skipped_old + 1
            end
            if key ~= "" and newer then
                local ok, res = Err.safe("misc", "home.sync.push", nil,
                    function() return client:saveBookProgress(b, li, { clientUpdatedAt = lt > 0 and lt or now_ms() }) end)
                local data = ok and type(res) == "table" and res.data or nil
                if ok and type(data) == "table" and data.accepted == false then
                    -- 服务端进度更新：采用返回快照覆盖本地与本次合并基准，不重试。
                    skipped_old = skipped_old + 1
                    local p = data.progress
                    if type(p) == "table" then
                        if tonumber(p.durChapterIndex) then b.durChapterIndex = tonumber(p.durChapterIndex) end
                        if tonumber(p.durChapterTime) then b.durChapterTime = norm_time(p.durChapterTime) end
                        local rb = remote_by_url[key]
                        if rb then
                            rb.durChapterIndex = tonumber(p.durChapterIndex) or rb.durChapterIndex
                            rb.durChapterPos = tonumber(p.durChapterPos) or rb.durChapterPos
                            rb.durChapterTime = norm_time(p.durChapterTime or rb.durChapterTime)
                            rb.durChapterTitle = p.durChapterTitle or rb.durChapterTitle
                            rb.progressClientId = p.progressClientId or rb.progressClientId
                        end
                    end
                elseif ok then
                    pushed = pushed + 1
                    if type(data) == "table" and type(data.progress) == "table" then
                        local p = data.progress
                        if tonumber(p.durChapterTime) then b.durChapterTime = norm_time(p.durChapterTime) end
                    elseif lt <= 0 then
                        b.durChapterTime = now_ms()
                    end
                else
                    failed = failed + 1
                end
            end
        end
        return { ok = true, remote = remote, pushed = pushed, failed = failed,
            skipped_old = skipped_old, ordered = order_pushed }
    end
    local pid = Subproc.start{ path = path, log_tag = "home.sync", child = function()
        local ok, res = Err.safe("misc", "home.sync.run", nil, compute)
        local ok_enc, text = Err.safe("misc", "home.sync.enc", nil,
            function() return Json.encode(ok and res or { ok = false, why = "run" }) end)
        Subproc.writeAtomic(path, ok_enc and text or '{"ok":false}')
    end }
    local seen_lines, last_shown = 0, nil
    local function flush_progress()
        local cur = Subproc.read(ppath)
        if not cur or cur == "" then return end
        local segs = {}
        for line in cur:gmatch("([^\n]+)\n") do segs[#segs + 1] = line end
        if #segs <= seen_lines then return end
        local first, last = segs[seen_lines + 1], segs[#segs]
        seen_lines = #segs
        local function show(seg)
            if seg == last_shown then return end
            last_shown = seg
            local n, total = seg:match("^(%d+)/(%d+)$")
            if n then Safe.safe(function() ProgressToast.update(T(_("正在同步 %1/%2"), n, total), 0.03, true) end) end
        end
        show(first); show(last)
    end
    local function deliver(res)
        if cleanup_entry then
            local LC = SHARED and SHARED.services and SHARED.services.lifecycle
            if LC and type(LC.remove_cleanup) == "function" then LC.remove_cleanup(cleanup_entry) end
            cleanup_entry = nil
        end
        Safe.safe(function() os.remove(ppath) end)
        Err.safe("misc", "home.sync.cb", nil, function() cb(res) end)
    end
    if not pid then deliver({ ok = false, why = "无法启动同步进程" }) return end
    Subproc.watch(pid, { scope = scope, path = path, interval = 0.15, first = 0.05, timeout = 90,
        timeout_reason = "连接超时", exit_reason = "请求进程无响应",
        on_poll = function() flush_progress(); return true end,
        on_result = function(text)
            flush_progress()
            local okd, res = Err.safe("misc", "home.sync.dec", nil, function() return Json.decode(text) end)
            deliver(okd and type(res) == "table" and res or { ok = false, why = "decode" })
        end,
        on_fail = function() deliver({ ok = false, why = "net" }) end })
end
-- 首页「同步」：把插件本地记录的书籍进度推到后端。
local function syncProgressFromHome(self, opts)
    local api = SHARED.services.home; if self._sync_home_pending then return end; self._sync_home_pending = true
    local no_push = type(opts) == "table" and opts.no_push == true
    local auth_epoch = SHARED.services.backend.currentAuthEpoch(self)
    local LC = SHARED and SHARED.services and SHARED.services.lifecycle
    local sync_cleanup
    local function finish_sync()
        if sync_cleanup then
            if LC and type(LC.remove_cleanup) == "function" then LC.remove_cleanup(sync_cleanup) end
            sync_cleanup = nil
        end
        self._sync_home_pending = nil
    end
    local scope
    scope, sync_cleanup = bind_home_cleanup(self, function()
        sync_cleanup = nil
        finish_sync()
        Safe.safe(function() ProgressToast.close() end)
    end)
    local function scope_alive() return not LC or (scope ~= nil and (type(LC.alive) ~= "function" or LC.alive(scope))) end
    if not scope_alive() then finish_sync() return end
    local function run_sync()
        local local_books = self.meta_cache:getShelf(nil) or {}
        local n_local = #local_books
        if n_local > 0 then Safe.safe(function() ProgressToast.show(T(_("正在同步 %1/%2"), "0", tostring(n_local)), { ack = true }) end) end
        syncProgressAsync(self, local_books, no_push, function(res)
            finish_sync()
            if not SHARED.services.backend.isAuthEpoch(self, auth_epoch) then
                Safe.safe(function() ProgressToast.close() end)
                return
            end
            Err.safe("misc", "home.sync.finish", nil, function()
                Err.safe("misc", "home.toast.close", nil, function() ProgressToast.close() end)
                if Autotest.enabled() then Autotest.log("sync_progress_closed=1") end
                if type(res) ~= "table" or not res.ok then
                    SHARED.services.backend.showBackendIssue(self, { title = _("同步失败"), msg = _("这次没同步成功"), note = _("缓存书架仍可阅读。") })
                    return
                end
                local remote = res.remote
                local bumped = res.bumped or {}
                for _, b in ipairs(local_books) do local nt = bumped[tostring(b.bookUrl or b.name or "")]; if nt then b.durChapterTime = nt end end
                if type(remote) == "table" and #remote > 0 then Safe.safe(function()
                    self.meta_cache:clearOrderDirty(); local merged = self.meta_cache:mergeShelf(remote, local_books) or remote; self.meta_cache:putShelf(merged)
                end) end
                local pushed, failed = tonumber(res.pushed) or 0, tonumber(res.failed) or 0
                if failed > 0 then SHARED.services.feedback.showInfo(self, T(_("同步失败 %1 本"), tostring(failed)))
                else
                    if pushed > 0 then logger.info("xread synced", pushed, "book progress entries") end
                    if Autotest.enabled() then Autotest.logf("sync_home pushed=%d skipped_old=%d", pushed, tonumber(res.skipped_old) or 0) end
                    if pushed > 0 then MessageBox.toast(T(_("已同步 %1 本"), tostring(pushed)), 3) end
                end
                Repaint.debounce("home.sync.refresh", 0.01, function()
                    Err.safe("misc", "home.refresh2", nil, function() api.refreshHomeIfOpen(self) end) end)
            end)
        end, scope)
    end
    local accepted = SHARED.services.backend.withBackend(self, function()
        if not scope_alive() then finish_sync() return end
        SHARED.services.backend.ensureLoginAsync(self, function(ok_login)
            if not ok_login or not scope_alive() then finish_sync() return end; run_sync()
        end)
    end, { on_fail = finish_sync })
    if not accepted then finish_sync() end
end
M.loginAsync = loginAsync; M.fetchShelfAsync = fetchShelfAsync; M.scheduleSilentOrderSync = scheduleSilentOrderSync
M.syncProgressFromHome = syncProgressFromHome; M.runSilentOrderSync = runSilentOrderSync
M.syncProgressAsync = syncProgressAsync; M.syncRemoteOrder = syncRemoteOrder
return M
