-- xread.koplugin/xread/menus/update.lua
local Autotest = require("xread.core.autotest"); local json_update = require("xread.core.json"); local UIManager = require("ui/uimanager")
local Subproc = require("xread.core.subproc"); local Timer = require("xread.core.timer"); local Trapper = require("ui/trapper")
local logger = require("logger"); local _ = require("gettext"); local T = require("ffi/util").template
local function home_shown(self) local w = self and self._home_view; return w ~= nil and not w._miu_closed and UIManager:isWidgetShown(w) end
local MessageBox = require("xread.panels.message_box")
local Perf = require("xread.core.perf")
local ProgressToast = require("xread.panels.progress_toast")
local Repaint = require("xread.uikit.repaint")
local Net, AsyncHttp
local Err = require("xread.core.err")
local guard = Err.scope("update", "update.guard").safe
local checkUpdateBest, UpdateJobs, BootManage, UpdateAbout
local M = {}; local install_boot, install_update_check, install_about, install_apply
function M.setup(env)
    local XRead = env.XRead; Net, AsyncHttp = env.Net, env.AsyncHttp
    local Updater = require("xread.menus.updater"); local InfoPanel = require("xread.panels.info_panel")
    UpdateJobs = require("xread.menus.update_jobs").setup{
        Timer = Timer, AsyncHttp = AsyncHttp, Subproc = Subproc, json = json_update,
        guard = guard, logger = logger, Net = Net, now_ms = env.now_ms,
        makeUpdater = function(client, net) return require("xread.menus.updater"):new{ client = client, net = net } end,
    }
    UpdateAbout = require("xread.menus.update_about").setup{ Autotest = Autotest, json_update = json_update, UIManager = UIManager,
        Timer = Timer, UpdateJobs = UpdateJobs, guard = guard, Net = Net, AsyncHttp = AsyncHttp, Repaint = Repaint, logger = logger, _ = _, T = T, Updater = Updater, InfoPanel = InfoPanel }
    local BOOT_TARGETS = {{ key = "home", label = _("我的首页"), desc = nil }, { key = "shelf", label = _("我的书架"), desc = nil }, { key = "koreader", label = _("原生界面"), desc = nil }}
    BootManage = require("xread.menus.boot_manage").setup{
        SHARED = env.SHARED, guard = guard, Autotest = Autotest,
        AutoSleep = require("xread.menus.autosleep"), Frontlight = require("xread.core.activity_status"),
        PanelMetrics = require("xread.panels.panel_metrics"), MenuBuilder = require("xread.panels.menu_builder"),
        SettingRows = require("xread.panels.setting_rows"), Repaint = Repaint,
        LightControl = require("xread.uikit.reader_light_control"), BootTargets = BOOT_TARGETS,
    }
    local api = {}; env.SHARED.services.boot = api
    install_boot(XRead, env, BOOT_TARGETS, api)
    install_update_check(XRead, env); install_about(XRead, env)
    install_apply(XRead, env, api)
end
install_boot = function(XRead, env, BOOT_TARGETS, api)
    local SHARED = env.SHARED
    function api.bootTarget(self)
        local v = tostring(SHARED.services.settings_log.getSetting(self, "boot_target", "home") or "home")
        for _i, t in ipairs(BOOT_TARGETS) do
            if t.key == v then return v end
        end
        return "home"
    end
    function api.refreshHomeForShelfLayout(self)
        local hv = self._home_view
        if not hv or hv._miu_closed then return false end
        local ok = guard(function()
            SHARED.services.home.showHome(self, self._home_shelf_page or 1)
        end)
        return ok == true
    end
    function api.showBootManage(self) return BootManage.show(self) end
    require("xread.menus.update_wallpaper").setup(XRead, env, {
        Subproc = Subproc, json_update = json_update, ProgressToast = ProgressToast,
        Trapper = Trapper, guard = guard, logger = logger, T = T, _ = _,
    })
    local BOOT_RETRY_MAX = 200
    function api.applyBootTarget(self)
        if Autotest.enabled() and not os.getenv("XREAD_AUTOTEST_BOOT") then return end
        if SHARED.runtime:get("boot_target_started") then return end
        SHARED.runtime:set("boot_target_started", true)
        local target = api.bootTarget(self)
        if target == "koreader" then return end
        local function go(attempt)
            attempt = tonumber(attempt) or 1
            if SHARED.session:get("open_path") or self._opening_book then return end
            local top = UIManager:getTopmostVisibleWidget()
            local own_top = (top == self._home_view) or (top == self._shelf_view)
            local base_ui = self.ui or Context.current(self)
            local base_ready = base_ui ~= nil and UIManager:isWidgetShown(base_ui)
            if not own_top and not base_ready and (top == nil or (top ~= base_ui and top ~= Context.current(self))) then
                if attempt < BOOT_RETRY_MAX then
                    Timer.after("menu.update.boot_retry", 0.1, function() go(attempt + 1) end, Timer.app_scope())
                else
                    logger.warn("xread boot_target wait timeout", target, tostring(top))
                end
                return
            end
            logger.info("xread boot_target open", target, "attempt=" .. tostring(attempt))
            if os.getenv("XREAD_AUTOTEST") == "open" then return end
            if target == "shelf" then
                if self._home_view and not self._home_view._miu_closed then
                    UIManager:close(self._home_view)
                    self._home_view = nil
                end
                SHARED.services.shelf.openShelf(self)
            else
                if home_shown(self) then return end
                SHARED.services.home.openHome(self)
            end
        end
        Timer.after("menu.update.boot_start", 0.05, function() go(1) end, Timer.app_scope())
    end
end
install_update_check = function(XRead, env)
    local SHARED = env.SHARED; local api = SHARED.services.update or {}; SHARED.services.update = api
    function api._notifyUpdateWhenHomeReady(self, attempt)
        attempt = tonumber(attempt) or 0
        if SHARED.session:get("open_path") or self._opening_book or not home_shown(self) then
            self._update_pending_notice = true
            return
        end
        if self._home_covers_busy == true and attempt < 25 then
            Timer.after("menu.update.notify_retry", 1, function() SHARED.services.update._notifyUpdateWhenHomeReady(self, attempt + 1) end, Timer.app_scope())
            return
        end
        Timer.next_tick(function() SHARED.services.update.notifyUpdateAvailable(self) end, Timer.app_scope())
    end
    function api.notifyUpdateAvailable(self)
        local info = self._update_info
        if not info or not info.newer then return end
        local via_local = tostring(info.via or "") == "local"
        local text = via_local
            and T(_("本地更新目录里已备好新版本 %1，更新后自动重启。"),
                tostring(info.remote_version or ""))
            or T(_("发现新版本 %1（当前 %2）。"),
                tostring(info.remote_version or ""), tostring(info.local_version or ""))
        local notice
        notice = MessageBox.show{
            msg = _("发现新版本"),
            note = text,
            sticky = true,
            buttons = {
                { text = _("稍后"), callback = function() end },
                { text = _("更新"), bold = true,
                  callback = function()
                      if notice then guard(function() notice:close() end) end
                      if info.newer and self._update_manifest then
                          Timer.next_tick(function() SHARED.services.update.confirmUpdate(self) end, Timer.app_scope())
                      else
                          SHARED.services.update.showAboutPanel(self)
                      end
                  end },
            },
        }
    end
    local runUpdateCheck
    function api.quietUpdateCheck(self, delay)
        if os.getenv("XREAD_NO_UPDATER") == "1" then return end
        if self._update_check_started then return end
        self._update_check_started = true
        Timer.after("menu.update.quiet_check", delay or 120, function() runUpdateCheck(self) end, Timer.app_scope())
    end
    local function handleUpdateResult(self, manifest, info)
        if Autotest.enabled() then
            Autotest.log("update_checked newer=" .. tostring(info.newer)
                .. " local=" .. tostring(info.local_version)
                .. " remote=" .. tostring(info.remote_version))
        end
        if info.newer and self._update_notified ~= info.remote_version then
            self._update_notified = info.remote_version
            self._update_manifest = manifest
            self._update_info = info
            self._update_notes = tostring(manifest.notes or "")
            logger.info("xread update available",
                tostring(info.local_version), "->", tostring(info.remote_version))
            if SHARED.session:get("open_path") or self._opening_book then
                self._update_pending_notice = true
            else
                SHARED.services.update._notifyUpdateWhenHomeReady(self)
            end
        end
    end
    local function runUpdateCheckSyncLegacy(self)
        Perf.finish("update_check", "skip_no_subproc")
        logger.warn("xread quiet update check skipped: subprocess unavailable")
    end
    runUpdateCheck = function(self)
        Perf.begin("update_check")
        if not Subproc.available() then
            runUpdateCheckSyncLegacy(self)
            return
        end
        local result_path = UpdateJobs.resultPath()
        local pid = Subproc.start{
            path = result_path, log_tag = "update_check",
            child = function() UpdateJobs.childUpdateCheck(self, result_path, SHARED, checkUpdateBest) end,
        }
        if not pid then
            runUpdateCheckSyncLegacy(self)
            return
        end
        Subproc.watch(pid, {
            scope = Timer.app_scope(),
            path = result_path, interval = .3, timeout = 25,
            on_result = function(text)
                local ok_dec, data = guard(function() return json_update.decode(text) end)
                Perf.finish("update_check", "via=subprocess")
                if ok_dec and type(data) == "table" and data.ok and data.manifest and data.info then
                    handleUpdateResult(self, data.manifest, data.info)
                else
                    logger.warn("xread quiet update check failed (child):",
                        tostring(ok_dec and data and data.err or "no result"))
                end
            end,
            on_fail = function(reason, kind)
                Perf.finish("update_check", kind == "timeout" and "via=subprocess,timeout" or "via=subprocess,no-result")
                logger.warn("xread update check child failed:", tostring(reason))
            end,
        })
    end
end
install_about = function(XRead, env)
    local SHARED = env.SHARED; local api = SHARED.services.update or {}; SHARED.services.update = api
    UpdateAbout.install(env, api)
    function checkUpdateBest(updater) return UpdateAbout.checkUpdateBest(updater) end
end
local UPDATE_PROGRESS_INTERVAL_MS = 1000
install_apply = function(XRead, env, api)
    local SHARED = env.SHARED; api = SHARED.services.update or {}; SHARED.services.update = api
    local now_ms, readable_error, Context = env.now_ms, env.readable_error, env.Context
    function api.checkForUpdateInteractive(self)
        if self._update_checking then
            logger.info("xread update check ignored: already running")
            return
        end
        local function local_update()
            local ok_l, lm, li = guard(function() local u = require("xread.menus.updater"):new{ client = self.client, net = Net }; return u:checkLocal() end)
            if ok_l and lm and li and li.newer then if Autotest.enabled() then Autotest.log("update_local_found version=" .. tostring(li.remote_version)) end; return lm, li end
        end
        if tostring(SHARED.services.backend.backendAddress(self) or "") == "" then
            local lm, li = local_update()
            if not lm then SHARED.services.feedback.showInfo(self, _("请先在菜单中填写后端地址与账号密码")); return end
            self._update_manifest, self._update_info, self._update_pending_notice, self._update_notified = lm, li, nil, li.remote_version
            Timer.next_tick(function() guard(function() SHARED.services.update.confirmUpdate(self) end) end, Timer.app_scope()); return
        end
        self._update_check_attempt = (self._update_check_attempt or 0) + 1
        local attempt, lock_key, cleanup_entry = self._update_check_attempt, nil, nil
        self._update_checking = true
        local function detach_cleanup()
            if cleanup_entry then
                local LC = SHARED.services.lifecycle
                if LC and type(LC.remove_cleanup) == "function" then guard(function() LC.remove_cleanup(cleanup_entry) end) end
                cleanup_entry = nil
            end
        end
        local function done()
            if self._update_check_attempt ~= attempt then return end
            self._update_checking = false
            detach_cleanup()
            if lock_key then Timer.cancel(lock_key); lock_key = nil end
        end
        lock_key = Timer.after("menu.update.interactive_lock", 40, done, Timer.app_scope())
        local box
        local cancelled = false
        local function clear_box_ref()
            cancelled = true
            if self._update_check_box == box then self._update_check_box = nil end
            if self._update_confirm_box == box then self._update_confirm_box = nil end
        end
        local function box_alive() return box ~= nil and not box._closed and UIManager:isWidgetShown(box) end
        local function record_notice(msg, note)
            if Autotest.enabled() then
                self._last_notice_text = tostring(msg or "") .. " || " .. tostring(note or "")
                Autotest.log("update_check_updated len="
                    .. tostring(#(tostring(msg or "") .. tostring(note or ""))))
            end
        end
        local function show_result(msg, note, buttons)
            if cancelled then return nil end
            if box_alive() then
                box:setContent{
                    title = _("检查更新"),
                    msg = msg,
                    note = note,
                    buttons = buttons or { { text = _("知道了"), bold = true } },
                }
                record_notice(msg, note)
                return box
            end
            box = MessageBox.show{
                title = _("检查更新"),
                msg = msg,
                note = note,
                reserve_note = true,
                dismissable = true,
                buttons = buttons or { { text = _("知道了"), bold = true } },
                on_close = clear_box_ref,
            }
            self._update_check_box = box
            record_notice(msg, note)
            return box
        end
        local function fail_with(reason)
            if cancelled then return end
            reason = readable_error(tostring(reason or ""))
            if reason:find("没有检查可用的最新版本", 1, true) then
                logger.warn("xread update check no package:", tostring(reason))
                local ok_u, updater = guard(function()
                    return require("xread.menus.updater"):new{ client = self.client, net = Net }
                end)
                local local_v = ok_u and updater and updater:getLocalVersion() or nil
                show_result(local_v and T(_("当前 %1 已是最新版本"), tostring(local_v))
                    or _("当前已是最新版本"))
                return
            end
            logger.warn("xread update check failed:", tostring(reason))
            show_result(UpdateJobs.failureText(reason))
        end
        local function on_result(ok, manifest, info, err_text)
            if self._update_check_attempt ~= attempt then return end
            done()
            if cancelled then return end
            if not ok or not manifest or not info then
                manifest, info = local_update()
                if not manifest then fail_with(err_text); return end
                ok = true
            end
            self._update_manifest = manifest
            self._update_info = info
            self._update_pending_notice = nil
            if not info.newer then
                show_result(T(_("当前 %1 已是最新版本"), tostring(info.local_version)))
                return
            end
            self._update_notified = info.remote_version
            local reuse_box = box
            Timer.next_tick(function()
                if cancelled then return end
                guard(function() SHARED.services.update.confirmUpdate(self, reuse_box) end)
            end, Timer.app_scope())
        end
        box = MessageBox.show{
            title = _("检查更新"),
            msg = _("正在检查更新…"),
            note = _("正在连接更新服务，请稍候。"),
            reserve_note = true,
            dismissable = true,
            buttons = {
                { text = _("取消"), callback = function() cancelled = true; done() end },
            },
            on_close = function() clear_box_ref(); done() end,
        }
        self._update_check_box = box
        local LC = SHARED.services.lifecycle
        local app_scope = Timer.app_scope()
        if LC and app_scope and type(LC.add_cleanup) == "function" then
            cleanup_entry = LC.add_cleanup(app_scope, function()
                cleanup_entry = nil
                self._update_check_attempt = attempt + 1
                cancelled = true
                self._update_checking = false
                if lock_key then Timer.cancel(lock_key); lock_key = nil end
                if box_alive() then guard(function() box:close() end) end
                if self._update_check_box == box then self._update_check_box = nil end
                if self._update_confirm_box == box then self._update_confirm_box = nil end
            end)
        end
        local accepted = SHARED.services.backend.withBackend(self, function()
            if cancelled or self._update_check_attempt ~= attempt then return end
            if not UpdateJobs.runUpdateCheckAsync(self, on_result, 25, SHARED, checkUpdateBest, app_scope) then
                done()
                fail_with("检查更新不可用")
            end
        end, {
            force = true, quiet = true, timeout = 2.5,
            on_fail = function(reason) on_result(false, nil, nil, reason) end,
        })
        if accepted == false then
            if self._update_checking then
                done()
                show_result(_("检查更新不可用"))
            end
        end
    end
    function api.confirmUpdate(self, existing_box)
        local manifest, info = self._update_manifest, self._update_info
        if not manifest or not info then return end
        if not info.newer then
            return
        end
        local existing = self._update_confirm_box
        if existing then
            if UIManager:isWidgetShown(existing) then return end
            self._update_confirm_box = nil
        end
        local candidate = existing_box
        if not (candidate and not candidate._closed and UIManager:isWidgetShown(candidate)) then
            candidate = self._update_check_box
        end
        if self._more_panel_view then
            local panel = self._more_panel_view
            self._more_panel_view = nil
            if SHARED.runtime:get("more_panel") == panel then SHARED.runtime:set("more_panel", nil)end
            guard(function() Repaint.close(panel) end)   -- 0.6.132
            if Autotest.enabled() then
                Autotest.log("confirm_closed_about_panel")
            end
        end
        local body = T(_("新版本 %1 已就绪。"), tostring(info.remote_version))
        local note = _("安装后自动重启，阅读进度不受影响。")
        local owner = self
        local box
        local function finish(ok)
            if owner._update_confirm_box == box then owner._update_confirm_box = nil end
            if ok then SHARED.services.update.applyUpdateFlow(self, manifest) end
        end
        local buttons = {
            {
                text = _("忽略"),
                callback = function() finish(false) end,
            },
            {
                text = _("升级"), bold = true,
                callback = function() finish(true) end,
            },
        }
        local can_reuse = candidate and not candidate._closed
            and UIManager:isWidgetShown(candidate)
        if can_reuse then
            box = candidate
            box:setContent{
                title = _("检查更新"),
                msg = body,
                note = note,
                buttons = buttons,
            }
            self._update_check_box = box
        else
            box = MessageBox.show{
                title = _("检查更新"),
                msg = body,
                note = note,
                reserve_note = true,
                dismissable = true,
                buttons = buttons,
                on_close = function()
                    if owner._update_confirm_box == box then owner._update_confirm_box = nil end
                    if owner._update_check_box == box then owner._update_check_box = nil end
                    finish(false)
                end,
            }
            self._update_check_box = box
        end
        self._update_confirm_box = box
        if Autotest.enabled() then
            Autotest.log("update_confirm_shown ok=升级")
        end
    end
    function api.applyUpdateFlow(self, manifest)
        if not manifest then return end
        if self._update_installing then
            logger.info("xread update install ignored: already running")
            return
        end
        self._update_installing = true
        local scope = Timer.app_scope()
        local LC = SHARED.services.lifecycle
        local cleanup_entry
        local function detach_cleanup()
            if cleanup_entry and LC and type(LC.remove_cleanup) == "function" then
                LC.remove_cleanup(cleanup_entry)
            end
            cleanup_entry = nil
        end
        if LC and scope and type(LC.add_cleanup) == "function" then
            cleanup_entry = LC.add_cleanup(scope, function()
                cleanup_entry = nil
                if self._update_installing then
                    self._update_installing = false
                    guard(function() ProgressToast.close() end)
                    guard(function() Trapper:clear() end)
                end
            end)
        end
        ProgressToast.show(manifest.local_file and _("正在安装本地更新包…") or _("正在下载更新包…"), {
            title = _("更新软件"),
            activity = _("更新中"),
            ack = true,
        })
        local function finish_ok(changed, skipped)
            detach_cleanup()
            self._update_installing = false
            ProgressToast.close()
            Trapper:clear()
            self._update_manifest = nil
            self._update_info = nil
            logger.info("xread update installed:",
                tostring(changed), "changed,", tostring(skipped), "skipped")
            SHARED.services.feedback.showInfo(self, {
                msg = T(_("更新完成（变更%1个，未变更%2个文件）"),
                    tostring(changed), tostring(skipped)),
                note = _("正在重启 KOReader…"),
            })
            Timer.after("menu.update.restart", 3, function()
                local ok = guard(function() UIManager:restartKOReader() end)
                if not ok then
                    SHARED.services.feedback.showInfo(self, _("自动重启失败，请手动重启 KOReader 使更新生效"))
                end
            end, Timer.app_scope())
        end
        local function finish_fail(reason)
            detach_cleanup()
            self._update_installing = false
            ProgressToast.close()
            Trapper:clear()
            logger.warn("xread update install failed:", tostring(reason))
            local msg = tostring(reason or "")
            if type(readable_error) == "function" then msg = readable_error(msg) end
            if msg == "" then msg = _("更新失败") end
            SHARED.services.feedback.showInfo(self, { title = _("更新失败"), msg = msg })
        end
        local function on_progress(pct, done, cnt, name)
            ProgressToast.update(T(_("正在更新 %1%（%2/%3） %4"),
                tostring(pct), tostring(done), tostring(cnt), tostring(name or "")))
        end
        local started = UpdateJobs.runUpdateInstallAsync(self, manifest, on_progress,
            function(ok, changed, skipped, err)
                if ok then finish_ok(changed, skipped) else finish_fail(err) end
            end, 600, SHARED, scope)
        if started then return end
        SHARED.services.backend.runQuiet(self, function()
            local ok_run, run_id, run_text = Err.safe("update", "update.apply.fallback", nil, function()
                local updater = require("xread.menus.updater"):new{ client = self.client, net = Net }
                local last_t = 0
                local last_text
                local function on_progress_sync(done, total, path)
                    local d, cnt = tonumber(done) or 0, tonumber(total) or 0
                    local t = now_ms()
                    if t - last_t < UPDATE_PROGRESS_INTERVAL_MS then return end
                    local pct = cnt > 0 and math.floor(d * 100 / cnt) or 0
                    local name = tostring(path or ""):match("[^/]+$") or tostring(path or "")
                    local text = T(_("正在更新 %1%（%2/%3） %4"),
                        tostring(pct), tostring(d), tostring(cnt), name)
                    if text == last_text then return end
                    last_t = t
                    last_text = text
                    ProgressToast.update(text)
                end
                local changed, skipped
                if manifest.local_file then
                    changed, skipped = updater:applyLocalPackage(manifest, on_progress_sync)
                else
                    changed, skipped = updater:apply(manifest, on_progress_sync)
                end
                finish_ok(changed, skipped)
            end)
            if not ok_run then
                local reason = run_text or run_id
                Timer.next_tick(function() finish_fail(reason) end, Timer.app_scope())
            end
        end)
    end
end
return M
