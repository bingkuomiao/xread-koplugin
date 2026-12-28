-- xread/menus/autosleep.lua
local Device = require("device")
local UIManager = require("ui/uimanager")
local Timer = require("xread.core.timer")
local Err = require("xread.core.err")
local Plog = require("xread.core.plog")
local Safe = Err.scope("autosleep")
local M = {}
M.DEFAULT_IDLE_MINUTES = 15
M.DEFAULT_IDLE_SECONDS = 900
M.MAX_IDLE_MINUTES = 24 * 60
M.TIMER_KEY = "autosleep.idle"
M.DETECT_KEY = "autosleep.detect"
local runtime = {
    plugin = nil,
    hooked = false,
    mode = "idle",       -- idle | native | fallback | disabled
    suspended = false,
    timer_armed = false,
    last_input = 0,
    cover_checked = false,
}

local function settings_service() return runtime and runtime.shared and runtime.shared.services and runtime.shared.services.settings_log or nil end
local function setting_value(plugin, key)
    local svc = settings_service()
    if not plugin or not svc or type(svc.getSetting) ~= "function" then return nil end
    local ok, v = Safe.probe(svc.getSetting, plugin, key)
    return ok and v or nil
end
local function save_setting(plugin, key, value)
    local svc = settings_service()
    if plugin and svc and type(svc.saveSetting) == "function" then Safe.safe(svc.saveSetting, plugin, key, value) end
end
local function clock()
    local ok, v = Safe.probe(function() return UIManager:getElapsedTimeSinceBoot() end)
    if ok and tonumber(v) then return tonumber(v) end
    return os.time()
end
local function pinlock_module()
    local ok, mod = Safe.probe(require, "xread.menus.pinlock")
    if ok and type(mod) == "table" then return mod end
    return nil
end
function M.normalize_minutes(value)
    local minutes = tonumber(value)
    if minutes == nil or minutes ~= minutes then return M.DEFAULT_IDLE_MINUTES end
    if minutes == 10 then return 15 end
    return minutes
end
--- 分钟 → 秒。nil/非法值按默认 15 分钟；<=0 表示关闭。
function M.timeout_seconds(value)
    local minutes = M.normalize_minutes(value)
    if minutes <= 0 then return 0 end
    if minutes > M.MAX_IDLE_MINUTES then minutes = M.MAX_IDLE_MINUTES end
    return math.floor(minutes * 60 + 0.5)
end
--- 纯判定：距上次输入是否已达到休眠阈值。
function M.due(elapsed, timeout)
    elapsed = tonumber(elapsed) or 0
    timeout = tonumber(timeout) or 0
    return timeout > 0 and elapsed >= timeout
end
local function powerd()
    local ok, p = Safe.probe(function() return Device:getPowerDevice() end)
    if ok and type(p) == "table" then return p end
    local ok2, p2 = Safe.probe(function() return Device.powerd end)
    if ok2 and type(p2) == "table" then return p2 end
    return nil
end
local hide_bar_last = 0
local hide_bar_done = false
local function is_kindle_device()
    if not Device then return false end
    -- KOReader 的 Device.isKindle 在真实设备上是方法（Device:isKindle()），
    if type(Device.isKindle) == "function" then
        local ok, kindle = Safe.probe(function() return Device:isKindle() end)
        return ok and kindle == true
    end
    return Device.isKindle == true
end
function M.hide_kindle_statusbar(force)
    if not is_kindle_device() then return false end
    if not force and hide_bar_done then return true end
    local now = os.time()
    if not force and hide_bar_last > 0 and now - hide_bar_last < 5 then return true end
    hide_bar_last = now
    local cmd = table.concat({
        "lipc-set-prop com.lab126.pillow interrogatePillow '{\"pillowId\": \"default_status_bar\", \"function\": \"nativeBridge.hideMe();\"}' >/dev/null 2>&1",
        "lipc-set-prop com.lab126.pillow disableEnablePillow disable >/dev/null 2>&1",
        "if [ -f /etc/upstart/statusbar.conf ]; then stop statusbar >/dev/null 2>&1; fi",
        "true",
    }, "; ")
    local ok = Safe.probe(function() os.execute(cmd) end)
    if ok then hide_bar_done = true end
    Plog.dlog("autosleep", "kindle_bar_hide ok=%s", tostring(ok))
    return ok
end
--- 0.8.16：退出 KOReader 回 Kindle 前恢复状态栏 / pillow，避免首页上移裁切顶部。
function M.show_kindle_statusbar()
    if not is_kindle_device() then return false end
    hide_bar_last = 0
    hide_bar_done = false
    local cmd = table.concat({
        "lipc-set-prop com.lab126.pillow disableEnablePillow enable >/dev/null 2>&1",
        "if [ -f /etc/upstart/statusbar.conf ]; then start statusbar >/dev/null 2>&1; fi",
        "lipc-set-prop com.lab126.pillow interrogatePillow '{\"pillowId\": \"default_status_bar\", \"function\": \"nativeBridge.showMe();\"}' >/dev/null 2>&1",
        "true",
    }, "; ")
    local ok = Safe.probe(function() os.execute(cmd) end)
    Plog.dlog("autosleep", "kindle_bar_restore ok=%s", tostring(ok))
    return ok
end
local function screensaver_ui_present()
    local ok_f, FM = Safe.probe(require, "apps/filemanager/filemanager")
    if ok_f and FM and FM.instance then return true end
    local ok_r, R = Safe.probe(require, "apps/reader/readerui")
    if ok_r and R and R.instance then return true end
    return false
end
local function collect_native()
    local out, seen = {}, {}
    local function add(p)
        if type(p) == "table" and not seen[p] then
            if p.name == "autosuspend" and type(p.task) ~= "function" and type(p.kindle_task) ~= "function" then return end
            seen[p] = true
            out[#out + 1] = p
        end
    end
    add(runtime.plugin and runtime.plugin.ui and runtime.plugin.ui.autosuspend)
    local ok_f, FM = Safe.probe(require, "apps/filemanager/filemanager")
    if ok_f and FM and FM.instance then add(FM.instance.autosuspend) end
    local ok_r, R = Safe.probe(require, "apps/reader/readerui")
    if ok_r and R and R.instance then add(R.instance.autosuspend) end
    return out
end
local function native_enabled(p)
    if type(p) ~= "table" or type(p._enabled) ~= "function" then return false end
    local ok, en = Safe.probe(p._enabled, p)
    return ok and en == true
end
local function any_native_enabled(list)
    for _i, p in ipairs(list) do
        if native_enabled(p) then return p end
    end
    return nil
end
--- 当前机型是否有霍尔传感器（Kindle 保护套合盖检测）。
function M.cover_supported()
    local p = powerd()
    if not p or type(p.hasHallSensor) ~= "function" then return false end
    local ok, has = Safe.probe(p.hasHallSensor, p)
    return ok and has == true
end
local function hw_cover_enabled()
    local p = powerd()
    if p and type(p.isHallSensorEnabled) == "function" then
        local ok, en = Safe.probe(p.isHallSensorEnabled, p)
        if ok then return en == true end
    end
    return false
end
--- 盒盖休眠当前偏好：优先看 KOReader 持久化设置，其次看传感器实际状态。
function M.cover_enabled()
    if G_reader_settings and type(G_reader_settings.has) == "function" then
        local ok_h, has = Safe.probe(G_reader_settings.has, G_reader_settings,
            "kindle_hall_effect_sensor_enabled")
        if ok_h and has then
            local ok_v, v = Safe.probe(G_reader_settings.readSetting, G_reader_settings,
                "kindle_hall_effect_sensor_enabled")
            if ok_v then return v == true end
        end
    end
    return hw_cover_enabled()
end
--- 开关盒盖休眠；不支持霍尔传感器的机型返回 false。
function M.set_cover_enabled(plugin, on)
    on = on == true
    if not M.cover_supported() then
        Plog.dlog("autosleep", "cover_set supported=0 on=%s", tostring(on))
        return false
    end
    local p = powerd()
    local ok = Safe.probe(function() p:onToggleHallSensor(on) end)
    if ok then save_setting(plugin, "cover_sleep_enabled_088", on) end
    -- onToggleHallSensor 同时控制霍尔传感器的合盖休眠(HALL_SUSPEND)与开盖唤醒(HALL_WAKEUP)。
    Plog.dlog("autosleep", "cover_set supported=1 on=%s ok=%s close=sleep open=wake", tostring(on), tostring(ok))
    return ok
end
function M.ensure_cover_events(plugin)
    if not M.cover_supported() then
        Plog.dlog("autosleep", "cover supported=0 enabled=0 action=unsupported")
        return false
    end
    if setting_value(plugin, "cover_sleep_default_0788") == true then
        local cur = M.cover_enabled()
        Plog.dlog("autosleep", "cover supported=1 enabled=%s action=keep", tostring(cur))
        return cur
    end
    local enabled = M.set_cover_enabled(plugin, true)
    save_setting(plugin, "cover_sleep_default_0788", true)
    Plog.dlog("autosleep", "cover supported=1 enabled=%s action=enable", tostring(enabled))
    return enabled
end
--- 当前空闲休眠分钟数（设置页展示用）。
function M.get_idle_minutes(plugin)
    local v = setting_value(plugin, "auto_sleep_minutes")
    if v ~= nil and v ~= "" then
        local n = tonumber(v)
        if n then return math.max(0, math.floor(M.normalize_minutes(n) + 0.5)) end
    end
    local natives = collect_native()
    if #natives > 0 then
        local best
        for _i, p in ipairs(natives) do
            local sec = tonumber(p.auto_suspend_timeout_seconds)
            if sec and sec > 0 and (not best or sec < best) then best = sec end
        end
        if best then return math.floor(M.normalize_minutes(best / 60) + 0.5) end
        return 0
    end
    return M.DEFAULT_IDLE_MINUTES
end
local function current_timeout_seconds()
    local v = setting_value(runtime.plugin, "auto_sleep_minutes")
    if v ~= nil and v ~= "" then return M.timeout_seconds(v) end
    return M.timeout_seconds(M.DEFAULT_IDLE_MINUTES)
end
local function schedule_in(seconds)
    if runtime.suspended or runtime.mode ~= "fallback" then return end
    runtime.timer_armed = true
    Timer.after(M.TIMER_KEY, math.max(1, tonumber(seconds) or 1), M.tick, Timer.app_scope())
end
local function apply_native_timeout(natives, seconds, now)
    if G_reader_settings and type(G_reader_settings.saveSetting) == "function" then
        Safe.safe(G_reader_settings.saveSetting, G_reader_settings,
            "auto_suspend_timeout_seconds", seconds)
    end
    for _i, p in ipairs(natives) do
        p.auto_suspend_timeout_seconds = seconds
        Safe.safe(function() p.last_action_time = now end)
        if type(p._unschedule) == "function" then Safe.safe(p._unschedule, p) end
        if type(p._unschedule_kindle) == "function" then Safe.safe(p._unschedule_kindle, p) end
        if seconds > 0 then
            if type(p._start) == "function" then Safe.safe(p._start, p) end
            if type(p._start_kindle) == "function" then Safe.safe(p._start_kindle, p) end
        end
    end
end
--- 设置页/外部入口：调整空闲休眠分钟数（0 = 关闭）。
function M.set_idle_minutes(plugin, minutes)
    minutes = M.normalize_minutes(tonumber(minutes) or M.DEFAULT_IDLE_MINUTES)
    if minutes < 0 then minutes = 0 end
    if minutes > M.MAX_IDLE_MINUTES then minutes = M.MAX_IDLE_MINUTES end
    minutes = math.floor(minutes + 0.5)
    local seconds = M.timeout_seconds(minutes)
    save_setting(plugin, "auto_sleep_minutes", minutes)
    local natives = collect_native()
    if #natives > 0 then
        apply_native_timeout(natives, seconds, clock())
        runtime.mode = seconds > 0 and "native" or "disabled"
        runtime.timer_armed = false
        Timer.cancel(M.TIMER_KEY)
    else
        M.reload(plugin)
    end
    Plog.dlog("autosleep", "idle_set minutes=%s seconds=%s native=%s",
        tostring(minutes), tostring(seconds), tostring(#natives > 0))
    return seconds
end
local function defaults_once(plugin)
    if setting_value(plugin, "idle_sleep_default_0788") == true then return end
    local natives = collect_native()
    if #natives > 0 then
        local had_enabled = any_native_enabled(natives) ~= nil
        if not had_enabled then
            M.set_idle_minutes(plugin, M.DEFAULT_IDLE_MINUTES)
        end
        save_setting(plugin, "idle_sleep_default_0788", true)
        Plog.dlog("autosleep", "idle_default native=1 had_enabled=%s", tostring(had_enabled))
    else
        save_setting(plugin, "idle_sleep_default_0788", true)
        Plog.dlog("autosleep", "idle_default native=0 source=fallback")
    end
end
--- 重新判定由内置 AutoSuspend 还是本模块兜底定时器接管。
function M.reload(plugin)
    if plugin then runtime.plugin = runtime.plugin or plugin end
    Timer.cancel(M.TIMER_KEY)
    runtime.timer_armed = false
    runtime.suspended = false
    runtime.last_input = clock()
    local natives = collect_native()
    if #natives > 0 then
        local native = any_native_enabled(natives)
        if native then
            runtime.mode = "native"
            Plog.dlog("autosleep", "mode=native timeout=%s",
                tostring(native.auto_suspend_timeout_seconds))
        else
            runtime.mode = "disabled"
            Plog.dlog("autosleep", "mode=disabled source=native")
        end
        return
    end
    local seconds = current_timeout_seconds()
    if seconds <= 0 then
        runtime.mode = "disabled"
        Plog.dlog("autosleep", "mode=disabled source=fallback")
        return
    end
    runtime.mode = "fallback"
    schedule_in(seconds)
    Plog.dlog("autosleep", "mode=fallback timeout=%s", tostring(seconds))
end
--- 触发一次休眠（仅兜底定时器使用；内置 AutoSuspend 自己调用 UIManager:suspend）。
function M.suspend_now(reason, elapsed, timeout)
    if runtime.suspended then return false end
    local ok_c, can = Safe.probe(function()
        if type(Device.canSuspend) == "function" then return Device:canSuspend() end
        return true
    end)
    if not ok_c or can == false then
        Plog.dlog("autosleep", "trigger_reject reason=%s why=cannot_suspend", tostring(reason))
        return false
    end
    if not screensaver_ui_present() then
        Plog.dlog("autosleep", "trigger_reject reason=%s why=no_ui", tostring(reason))
        return false
    end
    Plog.dlog("autosleep", "trigger reason=%s elapsed=%s timeout=%s",
        tostring(reason), tostring(elapsed or -1), tostring(timeout or -1))
    local ok = Safe.probe(function() UIManager:suspend() end)
    if not ok then
        Plog.dlogw("autosleep", "trigger_fail reason=%s", tostring(reason))
        return false
    end
    return true
end
function M.tick()
    runtime.timer_armed = false
    if runtime.suspended or runtime.mode ~= "fallback" then return end
    local timeout = current_timeout_seconds()
    if timeout <= 0 then return end
    local now = clock()
    local last = tonumber(runtime.last_input) or now
    local elapsed = math.max(0, now - last)
    if M.due(elapsed, timeout) then
        local ok = M.suspend_now("idle", elapsed, timeout)
        if not ok then
            runtime.last_input = now
            schedule_in(math.min(60, math.max(10, timeout)))
        end
        return
    end
    schedule_in(math.max(1, timeout - elapsed))
end
M.RESUME_PROBE_KEY = "autosleep.resume_probe"
function M.onSuspend()
    runtime.suspended = true
    Safe.safe(function()
        local lc = runtime.shared and runtime.shared.services.lifecycle
        if lc then lc.suspend("autosleep") end
    end)
    runtime.timer_armed = false
    Timer.cancel(M.TIMER_KEY)
    Timer.cancel(M.RESUME_PROBE_KEY)
    Safe.safe(function()
        local plugin = runtime.plugin
        if plugin then
            plugin._conn_seq = (tonumber(plugin._conn_seq) or 0) + 1
            plugin._conn_pending = nil
        end
    end)
    Safe.safe(function()
        local pin = pinlock_module()
        if pin and type(pin.on_suspend) == "function" then pin.on_suspend() end
    end)
    Plog.dlog("autosleep", "event=suspend mode=%s", tostring(runtime.mode))
end
local resume_reconnect
local RESUME_PROBE_MAX_ATTEMPTS = 4
local function resume_should_probe(plugin)
    if not plugin or plugin._health_ok == true then return false end
    local backend = runtime.shared and runtime.shared.services.backend
    if not backend or type(backend.backendAddress) ~= "function" then return false end
    if tostring(backend.backendAddress(plugin) or ""):match("^%s*$") then return false end
    local ok_nm, NetworkMgr = Safe.probe(function() return require("ui/network/manager") end)
    if ok_nm and NetworkMgr and type(NetworkMgr.isWifiOn) == "function" then
        local ok_w, on = Safe.probe(function() return NetworkMgr:isWifiOn() end)
        if ok_w and on == false then return false end
    end
    return true
end
local function schedule_resume_retry(attempt)
    if runtime.suspended or (tonumber(attempt) or 1) >= RESUME_PROBE_MAX_ATTEMPTS then return end
    Timer.after(M.RESUME_PROBE_KEY, math.min(8, 2 * (tonumber(attempt) or 1)), function()
        if runtime.suspended then return end
        Safe.safe(function() resume_reconnect((tonumber(attempt) or 1) + 1) end)
    end, Timer.app_scope())
end
resume_reconnect = function(attempt)
    local plugin = runtime.plugin
    if not plugin then return false end
    local backend = runtime.shared and runtime.shared.services.backend
    attempt = tonumber(attempt) or 1
    Timer.cancel(M.RESUME_PROBE_KEY)
    local ok_clear = Err.safe("misc", "autosleep.resume", nil, function()
        if backend then backend.clearBackendDown(plugin) end
    end)
    if not ok_clear then return false end
    local ok = Err.safe("misc", "autosleep.resume", nil, function()
        if backend then
            backend.refreshConnStatus(plugin, "resume" .. (attempt > 1 and ("_retry" .. tostring(attempt)) or ""),
                function(ready)
                    if ready ~= true then schedule_resume_retry(attempt) end
                end, attempt < RESUME_PROBE_MAX_ATTEMPTS)
        end
    end)
    return ok == true
end
function M.onResume()
    runtime.suspended = false
    runtime.last_input = clock()
    Safe.safe(function()
        local lc = runtime.shared and runtime.shared.services.lifecycle
        if lc then lc.resume() end
        local plugin, shared = runtime.plugin, runtime.shared
        if plugin and shared and not shared.session:get("open_path") and plugin._home_view
            and not plugin._home_view._miu_closed then
            shared.services.home_ticker.startHomeTicker(plugin, plugin._home_view)
        end
    end)
    Safe.safe(function() M.hide_kindle_statusbar(false) end)
    Safe.safe(function()
        local pin = pinlock_module()
        if pin and type(pin.on_resume) == "function" then pin.on_resume() end
    end)
    Plog.dlog("autosleep", "event=resume mode=%s", tostring(runtime.mode))
    if runtime.mode == "fallback" then
        local timeout = current_timeout_seconds()
        if timeout > 0 then schedule_in(timeout) end
    end
    if resume_should_probe(runtime.plugin) then Safe.safe(function() resume_reconnect(1) end) end
end
--- 插件入口：在 XRead:init 里调用。可被 FM / ReaderUI 两个实例重复调用。
function M.setup(plugin, shared)
    runtime.shared = shared or runtime.shared
    if plugin then
        runtime.plugin = runtime.plugin or plugin
        if type(plugin.onSuspend) ~= "function" then
            plugin.onSuspend = function() M.onSuspend() end
        end
        if type(plugin.onResume) ~= "function" then
            plugin.onResume = function() M.onResume() end
        end
        if type(plugin.hideKindleStatusBar) ~= "function" then
            plugin.hideKindleStatusBar = function(a, b)
                local force = b
                if type(a) == "boolean" then force = a end
                return M.hide_kindle_statusbar(force)
            end
        end
        if type(plugin.showKindleStatusBar) ~= "function" then
            plugin.showKindleStatusBar = function() return M.show_kindle_statusbar() end
        end
    end
    Safe.safe(function()
        local pin = pinlock_module()
        if pin and type(pin.setup) == "function" then pin.setup(plugin) end
    end)
    Safe.safe(function() M.hide_kindle_statusbar(true) end)
    if not runtime.cover_checked then
        runtime.cover_checked = true
        Safe.safe(function() M.ensure_cover_events(plugin) end)
    end
    if runtime.hooked then return end
    runtime.hooked = true
    Safe.safe(function()
        UIManager.event_hook:register("InputEvent", function()
            if runtime.mode ~= "fallback" then return end
            runtime.last_input = clock()
            if not runtime.timer_armed and not runtime.suspended then
                local timeout = current_timeout_seconds()
                if timeout > 0 then schedule_in(timeout) end
            end
        end)
    end)
    -- 延迟一拍等 FileManager.instance / 内置 autosuspend 插件完成注册后再判定模式。
    Timer.after(M.DETECT_KEY, 1.0, function()
        if not runtime.plugin then return end
        defaults_once(runtime.plugin)
        M.reload(runtime.plugin)
    end, Timer.app_scope())
end
--- 诊断/测试用状态快照。
function M.debug_state()
    local natives = collect_native()
    return {
        mode = runtime.mode,
        suspended = runtime.suspended,
        timer_armed = runtime.timer_armed,
        native_count = #natives,
        native_enabled = any_native_enabled(natives) ~= nil,
        cover_supported = M.cover_supported(),
        cover_enabled = M.cover_enabled(),
    }
end
return M
