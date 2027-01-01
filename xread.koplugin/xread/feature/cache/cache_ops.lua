-- xread.koplugin/xread/feature/cache/cache_ops.lua
-- 缓存入口与操作：正文/书架的「删除」流程、选书预缓存、整本缓存（含人工中止）。
local Autotest = require("xread.core.autotest")
local Plog = require("xread.core.plog")
local UIManager = require("ui/uimanager")
local Menu = require("ui/widget/menu")
local Trapper = require("ui/trapper")
local Screen = require("device").screen
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template
local ffiutil = require("ffi/util")
local ProgressToast = require("xread.panels.progress_toast")
local MessageBox = require("xread.panels.message_box")
local Paths = require("xread.core.paths")
local LocalUtil = require("xread.core.local_util")
local guard = require("xread.feature.cache.guard")
local M = {}
function M.setup(env)
    local XRead = env.XRead
    local SHARED = env.SHARED; local api = SHARED.services.cache_ops or {}; SHARED.services.cache_ops = api
    local BOOK_DIR = Paths.bookDir()
    local bookCacheStem = env.bookCacheStem
    local active_cache_books = {}
    local readable_error = env.readable_error
    local reapSubProcess = env.reapSubProcess
    local function currentViewScope()
        local LC = SHARED.services.lifecycle
        if not LC or type(LC.current) ~= "function" then return nil, nil end
        return LC.current("home") or LC.current("book"), LC
    end
    local function scopeAlive(scope, LC)
        return not scope or (LC and type(LC.alive) == "function" and LC.alive(scope))
    end
    local function fetchShelfAsync(self, auth_epoch, cb, scope, alive)
        local Backend = SHARED.services.backend
        local task, task_err = Backend.clientTask(self, "cache.shelf.list", function(c)
            local ok_get, books, books_err = guard(function() return c:getBookshelf() end)
            if ok_get and type(books) == "table" then return { ok = true, books = books } end
            return { ok = false, err = tostring(books_err or books or "获取书架失败") }
        end, function(ok_task, data, err)
            if not Backend.isAuthEpoch(self, auth_epoch) then return end
            if alive and not alive() then return end
            if ok_task and type(data) == "table" and data.ok and type(data.books) == "table" then
                cb(true, data.books)
            else
                local why = type(data) == "table" and data.err or err
                cb(false, tostring(why or "获取书架失败"))
            end
        end, { timeout = 15, scope = scope })
        if not task and task_err ~= "unavailable" and Backend.isAuthEpoch(self, auth_epoch) then
            if alive and not alive() then return end
            cb(false, tostring(task_err or "无法启动后台任务"))
        end
    end
    function api.removeBookFlow(self, book)
        -- 同一本书正在删除或已删除成功时直接拦截，残留面板/旧卡片不会重复弹确认框或重复发 cache.remove；
        -- 正常防重入仍看确认框是否开着（见 _confirmRemoveBook），框一关就恢复。
        if book then
            if Autotest.enabled() then
                Autotest.logf("remove_flow_requested name=%s",
                    tostring(book.name or ""))
                Autotest.flush()
            end
            local co = SHARED.services.cache_ops
            if co.isBookDeleted and co.isBookDeleted(self, book) then
                if Autotest.enabled() then
                    Autotest.logf("remove_dedupe name=%s state=deleted", tostring(book.name or ""))
                    Autotest.flush()
                end
                -- 已删除书籍仍被旧界面卡片/旧快照显示时，长按不能静默无反应：不重复删除，直接把当前书架刷新为真实缓存。
                if co._refreshShelvesAfterRemove then
                    guard(function()
                        local books = self.meta_cache and self.meta_cache:getShelf(nil) or {}
                        co._refreshShelvesAfterRemove(self, book, books)
                    end)
                end
                return
            end
            if co.isBookRemoving and co.isBookRemoving(self, book) then
                if Autotest.enabled() then
                    Autotest.logf("remove_dedupe name=%s state=inflight", tostring(book.name or ""))
                    Autotest.flush()
                end
                return
            end
            co._confirmRemoveBook(self, book)
            return
        end
        local Backend = SHARED.services.backend
        local scope, LC = currentViewScope()
        local function alive() return scopeAlive(scope, LC) end
        Backend.withBackend(self, function()
            if not alive() then return end
            local auth_epoch = Backend.currentAuthEpoch(self)
            Backend.ensureLoginAsync(self, function(ok_login)
                if not alive() or not Backend.isAuthEpoch(self, auth_epoch) or not ok_login then return end
                fetchShelfAsync(self, auth_epoch, function(ok, books)
                    if not alive() then return end
                    if not ok or type(books) ~= "table" or #books == 0 then
                        SHARED.services.feedback.showInfo(self, _("书架为空或获取失败"))
                        return
                    end
                    local items = {}
                    for _i, b in ipairs(books) do
                        items[#items + 1] = {
                            text = (b.name or "?") .. "　" .. (b.author or ""),
                            callback = function() SHARED.services.cache_ops._confirmRemoveBook(self, b) end,
                        }
                    end
                    UIManager:show(Menu:new{
                        title = _("选择要删除的书"),
                        item_table = items,
                        width = Screen:getWidth(),
                        height = Screen:getHeight(),
                    })
                end, scope, alive)
            end, { scope = scope })
        end)
    end
    -- ---------- 整本预缓存（后端） ----------
    function api.chooseBookToCache(self)
        -- 无网时冻到超时后抛错，连错误提示都没有。改成先探活+异步登录+后台取书架，失败给原因。
        local Backend = SHARED.services.backend
        local scope, LC = currentViewScope()
        local function alive() return scopeAlive(scope, LC) end
        Backend.withBackend(self, function()
            if not alive() then return end
            local auth_epoch = Backend.currentAuthEpoch(self)
            Backend.ensureLoginAsync(self, function(ok_login)
                if not alive() or not Backend.isAuthEpoch(self, auth_epoch) or not ok_login then return end
                fetchShelfAsync(self, auth_epoch, function(ok, books)
                    if not alive() then return end
                    if not Backend.isAuthEpoch(self, auth_epoch) then return end
                    if not ok or type(books) ~= "table" then
                        local why = readable_error(tostring(books or ""))
                        SHARED.services.feedback.showInfo(self, { title = _("获取书架失败"), msg = why })
                        return
                    end
                    if #books == 0 then SHARED.services.feedback.showInfo(self, _("书架为空")); return end
                    local items = {}
                    for _i, book in ipairs(books) do
                        items[#items + 1] = {
                            text = (book.name or "?") .. "　" .. (book.author or ""),
                            callback = function()
                                if Autotest.enabled() then
                                    Autotest.log("cache_confirm ok=缓存")
                                end
                                MessageBox.confirm{
                                    title = _("缓存书籍"),
                                    msg = T(_("让服务器缓存「%1」？"), book.name or ""),
                                    note = _("缓存后阅读秒开，失败会提示。"),
                                    ok_text = _("缓存"),
                                    callback = function(ok2)
                                        if ok2 then SHARED.services.cache_ops.doCacheBook(self, book) end
                                    end,
                                }
                            end,
                        }
                    end
                    UIManager:show(Menu:new{
                        title = _("选择要缓存的书"),
                        item_table = items,
                        width = Screen:getWidth(),
                        height = Screen:getHeight(),
                    })
                end, scope, alive)
            end, { scope = scope })
        end)
    end
    function api.doCacheBook(self, book, count)
        if LocalUtil.isLocalBook(book, SHARED.session:get("local_reading")) then
            SHARED.services.feedback.showInfo(self, _("本地书籍已保存在服务器，无需重复缓存"))
            return
        end
        local stem = bookCacheStem(book)
        if active_cache_books[stem] then
            SHARED.services.feedback.showInfo(self, _("这本书的缓存任务还在进行中"))
            return
        end
        -- 未设置缓存章节数（50/100/全部 全取消）= 不缓存，先提示去首页设置
        local wanted = tonumber(count)
        if wanted == nil then wanted = SHARED.services.cache_admin.cacheDepthCount(self) end
        if wanted == nil then
            MessageBox.show{
                msg = _("请设置服务器预缓存章节数"),
                note = _("到首页「设置」里选择缓存深度后再试。"),
                sticky = true,
                dismissable = false,
                buttons = { { text = _("知道了") } },
            }
            return
        end
        -- 整本缓存是一条 SSE 长连接，几千章要跑几分钟。原来在 UI 线程同步跑，
        -- 这段时间界面完全无响应、无进度、不可取消，用户只能强杀 KOReader。
        -- 改成：子进程消费 SSE 并写进度文件，主进程轮询显示进度（网络不再占 UI 线程）。
        Plog.dlog("cache_book", "begin book=%s count=%d", tostring(book and book.name), wanted)
        active_cache_books[stem] = true
        local function release_book() active_cache_books[stem] = nil end
        Trapper:wrap(function()
            local opts = {
                count = wanted,   -- 0 = 全部章节
                concurrentCount = 8,
                refresh = 0,
            }
            local prog_file = BOOK_DIR .. "/" .. stem .. ".sseprog"
            local err_file = prog_file .. ".err"
            guard(os.remove, prog_file)
            guard(os.remove, err_file)
            local client = self.client
            local function writeProg(info, done)
                local f = io.open(prog_file .. ".tmp", "w")
                if not f then return end
                local okw = f:write(string.format("cached=%d ok=%d fail=%d state=%s",
                    info.cachedCount or 0, info.successCount or 0, info.failedCount or 0,
                    done and "end" or "run"))
                local okc = f:close()
                local okr, moved = guard(function() return os.rename(prog_file .. ".tmp", prog_file) end)
                if not (okw and okc and okr and moved) then
                    guard(os.remove, prog_file .. ".tmp")
                end
            end
            writeProg({}, false)
            local ok_fork, pid = guard(ffiutil.runInSubProcess, function()
                local last = {}
                local ok_req, req_err = guard(function()
                    client:cacheBookSSE(book, opts, function(info)
                        last = info
                        if info.isEnd then
                            logger.info("xread cache book done", tostring(info.cachedCount),
                                tostring(info.successCount), tostring(info.failedCount))
                        end
                        writeProg(info, info.isEnd)
                    end)
                end)
                if not ok_req then
                    local ep = err_file .. ".tmp"
                    local f = io.open(ep, "w")
                    local okw = f and f:write(tostring(req_err))
                    local okc = f and f:close()
                    if not (okw and okc and os.rename(ep, err_file)) then os.remove(ep) end
                end
                writeProg(last, true)
            end, false)
            if not (ok_fork and pid) then
                Trapper:clear()
                guard(os.remove, prog_file)
                guard(os.remove, prog_file .. ".tmp")
                release_book()
                SHARED.services.feedback.showInfo(self, { title = _("缓存失败"), msg = _("当前环境不支持后台任务") })
                return
            end
            local LC = SHARED.services.lifecycle
            local task_scope = LC and LC.task("cache_book:" .. tostring(stem), LC.app())
            if task_scope and type(LC.add_cleanup) == "function" then
                LC.add_cleanup(task_scope, function()
                    release_book()
                    guard(os.remove, err_file)
                    guard(os.remove, err_file .. ".tmp")
                    guard(os.remove, prog_file .. ".tmp")
                end)
            end
            local task_closed = false
            local function close_task()
                if task_scope and not task_closed then task_closed = true; LC.close(task_scope, "done") end
            end
            SHARED.services.subproc.track(pid, prog_file, task_scope)
            -- 主进程只轮询进度，不持有任何网络连接
            local deadline = os.time() + 3 * 3600
            -- 清掉「正在连接…」一类的残留提示，再显示进度框
            Trapper:clear()
            -- 进度框：只建一次，文字原地刷新（避免每轮新建空 InfoMessage 导致闪屏）
            ProgressToast.show(ProgressToast.hint(T(_("正在缓存到服务器：已处理 %1 章"), "0")),
                { buttons = true })
            local last_cached, last_t = -1, 0
            local user_aborted = false
            local done_seen = false
            local child_exited = false
            local progress_ok, progress_err = guard(function()
                while os.time() < deadline do
                    local text = ""
                    local pf = io.open(prog_file, "r")
                    if pf then
                        text = pf:read("*a") or ""
                        pf:close()
                    end
                    local state = text:match("state=(%w+)")
                    local cached = tonumber(text:match("cached=(%d+)")) or 0
                    if state == "end" then done_seen = true; break end
                    -- 子进程崩溃/OOM 时不会再写 state=end，不能空等 3 小时。
                    local alive = true
                    guard(function() alive = not ffiutil.isSubProcessDone(pid, false) end)
                    if not alive then child_exited = true; break end
                    local now = os.time()
                    local go_on
                    if cached ~= last_cached and now - last_t >= 1 then
                        last_cached, last_t = cached, now
                        go_on = ProgressToast.update(ProgressToast.hint(T(_("正在缓存到服务器：已处理 %1 章"), tostring(cached))))
                    else
                        go_on = ProgressToast.update(nil)
                    end
                    -- 用户点了进度框：不再等（子进程自己会结束，不阻塞界面）
                    if go_on == false then
                        user_aborted = true
                        break
                    end
                end
            end)
            local timed_out = (not done_seen) and (not child_exited) and (not user_aborted) and os.time() >= deadline
            ProgressToast.close()
            Trapper:clear()
            -- 轮询已结束：回收子进程。中止或超时时先杀掉，否则它还会在后台
            -- 按 SSE 继续把整本缓存完（可达数小时），用户却以为已经取消了。
            reapSubProcess(pid, user_aborted or timed_out or not progress_ok)
            local err_text
            local ef = io.open(err_file, "r")
            if ef then
                err_text = ef:read("*a")
                ef:close()
            end
            close_task()
            release_book()
            if not progress_ok then
                guard(os.remove, prog_file)
                guard(os.remove, err_file)
                logger.warn("xread cache book progress error:", tostring(progress_err))
                SHARED.services.feedback.showInfo(self, { title = _("缓存失败"), msg = _("缓存中断，进度窗口异常，已清理") })
                return
            end
            if user_aborted then
                guard(os.remove, prog_file)
                guard(os.remove, err_file)
                MessageBox.toast(_("已取消缓存"), 2)
                return
            end
            guard(os.remove, prog_file)
            guard(os.remove, err_file)
            if err_text and err_text ~= "" then
                -- 失败原因必须让用户看清楚：原来 showInfo 几秒就自动消失，
                -- 常常还没读完就没了，只能反复重试。改成置顶卡片，手动关闭。
                MessageBox.show{
                    msg = _("缓存失败"),
                    note = readable_error(err_text),
                    sticky = true,
                    dismissable = false,
                    buttons = { { text = _("知道了") } },
                }
            elseif not done_seen then
                MessageBox.show{
                    msg = _("缓存失败"),
                    note = child_exited and _("缓存进程异常退出，请重试") or _("缓存超时，请重试"),
                    sticky = true,
                    dismissable = false,
                    buttons = { { text = _("知道了") } },
                }
            end
        end)
    end
    -- ---------- 漫画：下载图片 -> 打包 CBZ -> 打开 ----------
    --- 某一话的本地包路径。一话一包：打开只需等当前这一话，
    --- 后续话由后台各自成包（跨话时直接切文件，不必重建当前包）。
end
return M
