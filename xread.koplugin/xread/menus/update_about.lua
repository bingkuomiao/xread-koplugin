local M = {}; function M.setup(deps)
    local Autotest, json_update, UIManager, Timer, UpdateJobs = deps.Autotest, deps.json_update, deps.UIManager, deps.Timer, deps.UpdateJobs
    local guard, Net, AsyncHttp, Repaint = deps.guard, deps.Net, deps.AsyncHttp, deps.Repaint
    local logger, _, T, Updater, InfoPanel = deps.logger, deps._, deps.T, deps.Updater, deps.InfoPanel
    local methods = {}
local function checkUpdateBest(updater)
    local ok_r, rmanifest, rinfo = guard(function() return updater:check() end)
    local ok_l, lmanifest, linfo = guard(function() return updater:checkLocal() end)
    local use_r = ok_r and rmanifest ~= nil and rinfo ~= nil and rinfo.newer == true
    local use_l = ok_l and lmanifest ~= nil and linfo ~= nil and linfo.newer == true
    if use_r and use_l then
        if updater.versionNewer(linfo.remote_version, rinfo.remote_version) then
            use_r = false
        else
            use_l = false
        end
    end
    if use_r then return rmanifest, rinfo end
    if use_l then return lmanifest, linfo end
    if ok_r and rmanifest and rinfo then return rmanifest, rinfo end
    if ok_l and lmanifest and linfo then return lmanifest, linfo end
    if not ok_r then error(tostring(rinfo or rmanifest), 0) end
    return nil
end
methods.checkUpdateBest = checkUpdateBest
function methods.install(env, api)
    local SHARED = env.SHARED
    local readable_error = env.readable_error
    local fetchAboutServerVersion
    function api.showAboutPanel(self, edge_panel)
        if self._about_panel_loading then return end
        if self._about_panel and self._about_panel.dialog
                and not self._about_panel.dialog._miu_closed
                and UIManager:isWidgetShown(self._about_panel.dialog) then
            return
        end
        UpdateJobs.cancelAboutFetch(self)
        self._about_panel_loading = true
        self._about_panel_edge = edge_panel == true
        local LC, app_scope = SHARED.services.lifecycle, Timer.app_scope()
        if LC and app_scope and type(LC.add_cleanup) == "function" then
            self._about_cleanup_entry = LC.add_cleanup(app_scope, function()
                self._about_cleanup_entry = nil; UpdateJobs.cancelAboutFetch(self)
                local panel = self._about_panel; self._about_panel, self._about_server_row = nil, nil
                if panel and panel.dialog then
                    if self._more_panel_view == panel.dialog then self._more_panel_view = nil end
                    if not panel.dialog._miu_closed and UIManager:isWidgetShown(panel.dialog) then guard(function() Repaint.close(panel.dialog) end) end
                end
            end)
        end
        Timer.after("menu.update.about_loading", 20, function() self._about_panel_loading = false end, Timer.app_scope())
        local updater = Updater:new{ client = self.client, net = Net }
        local plugin_v = updater:getLocalVersion() or _("未知")
        local fw = nil
        guard(function()
            local Device = require("device")
            if Device.firmwareRevision then
                local rev = Device:firmwareRevision()
                if rev and rev ~= "" then fw = tostring(rev) end
            end
        end)
        if not fw then
            guard(function()
                fw = require("version"):getCurrentRevision()
            end)
        end
        local model_v, kindle_fw, screen_res = updater:getDeviceInfo()
        self._about_info = { plugin_v = plugin_v, server_v = nil, fw = fw or _("未知"),
            model = model_v, kindle_fw = kindle_fw, screen_res = screen_res }
        SHARED.services.lifecycle.next_tick(function()
            self._about_panel_loading = false
            SHARED.services.update._showAboutPanel(self)
        end, Timer.app_scope())
        local fetch_token = self._about_fetch_token
        Timer.after("menu.update.about_fetch", 0.3, function()
            if self._about_fetch_token ~= fetch_token or not self._about_panel then return end
            fetchAboutServerVersion(self) end, Timer.app_scope())
    end
    fetchAboutServerVersion = function(self)
        if not self._about_panel or self._about_server_fetching then return end
        self._about_server_fetching = true
        local fetch_token = self._about_fetch_token
        local fetch_id = {}
        self._about_server_fetch_owner = fetch_id
        local function setRowLabel(label)
            local panel = self._about_panel
            if not panel then return end
            local ok, changed = panel:set_value("server", label)
            if ok and changed then
                guard(function() panel:repaint_row("server") end)
            end
        end
        local function alive()
            return self._about_panel ~= nil and self._about_fetch_token == fetch_token
        end
        local Backend = SHARED.services.backend
        local auth_epoch = Backend and type(Backend.currentAuthEpoch) == "function"
            and Backend.currentAuthEpoch(self) or nil
        local function epoch_ok()
            if not (Backend and type(Backend.isAuthEpoch) == "function") then return true end
            return Backend.isAuthEpoch(self, auth_epoch)
        end
        local function retry_if_stale()
            if self._about_server_fetch_owner ~= fetch_id then return end
            self._about_server_fetch_owner = nil
            self._about_server_fetching = nil
            Timer.cancel("menu.update.about_slow_hint")
            if not alive() then return end
            Timer.after("menu.update.about_auth_retry", 0.1, function()
                if alive() then fetchAboutServerVersion(self) end
            end, Timer.app_scope())
        end
        setRowLabel(_("检测中…"))
        local reason
        guard(function()
            local addr = SHARED.services.backend.backendAddress(self)
            if addr ~= "" then self.client.address = addr end
        end)
        local slow_hint = function()
            if self._about_server_fetching then
                setRowLabel(_("检测中，约 15 秒"))
            end
        end
        Timer.after("menu.update.about_slow_hint", 4, slow_hint, Timer.app_scope())
        local finishFetch
        finishFetch = function(err, code, body, why_override)
            if not alive() then return end
            if not epoch_ok() then retry_if_stale() return end
            Timer.cancel("menu.update.about_slow_hint")
            self._about_server_fetching = nil
            local v, why
            if why_override ~= nil and tostring(why_override) ~= "" then
                why = tostring(why_override)
            elseif err then
                why = err
            else
                local decoded
                local ok_dec = false
                if json_update then
                    ok_dec, decoded = guard(json_update.decode, tostring(body or ""))
                end
                local d = ok_dec and type(decoded) == "table" and decoded.data or nil
                if ok_dec and type(decoded) == "table" then
                    v = (type(d) == "table" and (d.currentVersion or d.version))
                        or decoded.currentVersion or decoded.version
                end
                if v ~= nil and tostring(v) ~= "" then
                    v = tostring(v)
                else
                    v = nil
                    why = (ok_dec and type(decoded) == "table" and tostring(decoded.errorMsg or ""))
                        or _("后端未返回版本号")
                    if why == "" then why = _("后端未返回版本号") end
                end
            end
            self._about_info = self._about_info or {}
            self._about_info.server_v = v
            local label
            if v then
                label = tostring(v)
            else
                local why_text = readable_error(tostring(why or reason or ""))
                local low = why_text:lower()
                if why_text == "" then
                    why_text = _("连不上后端")
                elseif why_text:find("管理密码", 1, true) then
                    why_text = _("需要管理密码")
                elseif why_text:find("超时", 1, true) or low:find("timeout", 1, true) then
                    why_text = _("连接超时")
                elseif why_text:find("拒绝", 1, true) or low:find("refused", 1, true) then
                    why_text = _("连接被拒绝")
                elseif why_text:find("登录", 1, true) then
                    why_text = _("未登录")
                elseif why_text:find("版本号", 1, true) then
                    why_text = _("后端未返回版本号")
                end
                label = T(_("未获取到（%1）"), why_text)
            end
            setRowLabel(label)
            if v then
                if Autotest.enabled() then Autotest.log("about_server_version " .. tostring(v)) end
            else
                logger.warn("xread backend version unavailable:", tostring(why or reason))
                if Autotest.enabled() then Autotest.log("about_server_version nil") end
            end
        end
        local function startFetch()
            if not alive() then return end
            if not epoch_ok() then retry_if_stale() return end
            local url = self.client:apiUrl("getVersionUpdate")
            local req
            req = AsyncHttp.get(url, { timeout = 22, scope = Timer.app_scope() }, function(err, code, body)
                if self._about_fetch_req == req then self._about_fetch_req = nil end
                finishFetch(err, code, body)
            end)
            self._about_fetch_req = req
        end
        if self.client.accessToken == nil then
            local user = tostring(SHARED.services.settings_log.getSetting(self, "username", "") or "")
            local pass = tostring(SHARED.services.settings_log.getSetting(self, "password", "") or "")
            if user ~= "" and pass ~= "" then
                if Backend and type(Backend.ensureLoginAsync) == "function" then
                    Backend.ensureLoginAsync(self, function(ok_login, login_err)
                        if not alive() then return end
                        if not epoch_ok() then retry_if_stale() return end
                        if not ok_login then
                            finishFetch(nil, nil, nil, tostring(login_err or "登录失败"))
                            return
                        end
                        startFetch()
                    end, { scope = Timer.app_scope() })
                    return
                end
            else
                reason = _("未设置账号密码")
            end
        end
        startFetch()
    end
    function api._showAboutPanel(self)
        local info = self._about_info or {}
        local server_label
        if info.server_v then
            server_label = tostring(info.server_v)
        else
            server_label = _("检测中…")
        end
        local fw_text = tostring(info.fw or "?")
        local fw_show = fw_text:match("^([^_]+)") or fw_text
        local plugin_v = tostring(info.plugin_v or "?")
        local model_show = tostring(info.model or _("未知"))
        local kfw_show = tostring(info.kindle_fw or _("未知"))
        kfw_show = kfw_show:gsub("%s*%b()", ""):gsub("%s*（.-）", ""):gsub("^%s+", ""):gsub("%s+$", "")
        if kfw_show:match("^[Vv]%d") then kfw_show = "v" .. kfw_show:sub(2)
        elseif kfw_show:match("^%d") then kfw_show = "v" .. kfw_show end
        local res_show = tostring(info.screen_res or _("未知"))
        if plugin_v ~= "?" and not plugin_v:match("^v") then plugin_v = "v" .. plugin_v end
        if plugin_v ~= "?"
                and Updater.channelOf(plugin_v) == "beta"
                and not plugin_v:lower():find("beta", 1, true) then
            plugin_v = plugin_v .. " beta"
        end
        local edge = self._about_panel_edge == true
        local dialog
        local close_self = function()
            UpdateJobs.cancelAboutFetch(self); if self._more_panel_view == dialog then self._more_panel_view = nil end
            self._about_server_row = nil; self._about_panel = nil
            Repaint.close(dialog)
        end
        local function close_and(fn)
            UpdateJobs.cancelAboutFetch(self); if self._more_panel_view == dialog then self._more_panel_view = nil end
            self._about_server_row = nil; self._about_panel = nil
            Repaint.close(dialog)
            SHARED.services.lifecycle.next_tick(fn, Timer.app_scope())
        end
        local Panel = InfoPanel.new{
            title = _("关于本机"),
            edge = edge,
            groups = {
                {
                    title = _("设备信息"),
                    rows = {
                        { label = _("设备信息"), value = model_show },
                        { label = _("设备固件"), key = "device_firmware", value = kfw_show },
                        { label = _("屏幕信息"), value = res_show },
                    },
                },
                {
                    title = _("版本信息"),
                    rows = {
                        { label = _("插件版本"), value = plugin_v },
                        { key = "server", label = _("后端版本"), value = server_label,
                            on_tap = function()
                                close_and(function() SHARED.services.update.showAboutPanel(self, edge) end)
                            end },
                        { label = _("固件版本"), value = fw_show },
                    },
                },
                {
                    title = _("版本更新"),
                    rows = {
                        { label = _("检查更新"), value = "", arrow = true,
                            on_tap = function()
                                SHARED.services.update.checkForUpdateInteractive(self)
                            end },
                    },
                },
            },
            hints = { _("优先请求后端版本校验；后端不可访问或不存在更新时，加载 xread/update/local 本地安装包（zip 为测试版本，tar.gz 为正式发布版本），校验确认后自动安装并重启。") },
            on_close = close_self,
        }
        dialog = Panel:show()
        self._about_panel = Panel
        self._about_server_row = Panel:row("server")
        self._more_panel_view = dialog
    end
end
    return methods
end; return M
