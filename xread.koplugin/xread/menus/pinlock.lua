local UIManager = require("ui/uimanager")
local Timer = require("xread.core.timer")
local Err = require("xread.core.err")
local Plog = require("xread.core.plog")
local Repaint; local ScreenClass
local sha2 = require("ffi/sha2")
local _ = require("gettext")
local T = require("ffi/util").template
local Safe = Err.scope("pinlock")
local M = {}
M.MIN_LEN = 4
M.MAX_LEN = 8
M.MAX_ATTEMPTS = 5
M.COOLDOWN_SECONDS = 30
M.COOLDOWN_TIMER = "pinlock.cooldown"
M.BOOT_TIMER = "pinlock.boot"
local shared_ref = nil
function M.set_ui(deps)
    deps = deps or {}
    Repaint = deps.repaint or Repaint
    ScreenClass = deps.screen_class or ScreenClass
    shared_ref = deps.shared or shared_ref
end
local runtime = {
    host = nil,
    loaded = false,
    enabled = false,
    hash = "",
    salt = "",
    locked = false,
    fail_count = 0,
    cooldown_until = 0,
    input = "",
    status = "",
    flow = nil,
    screen = nil,
    lock_shown = false,
    show_guard_installed = false,
    orig_show = nil,
    saver_guard_installed = false,
    screensaver = nil,
    orig_saver_show = nil,
    orig_saver_close = nil,
    saver_held = false,
    bg_bb = nil, bg_from_saver = false, allow_saver_show = false,
}
local function settings_service() return shared_ref and shared_ref.services and shared_ref.services.settings_log or nil end
local function plugin_get(plugin, key, default)
    local svc = settings_service()
    if plugin and svc and type(svc.getSetting) == "function" then
        local ok, v = Safe.probe(svc.getSetting, plugin, key, default)
        if ok and v ~= nil then return v end
    end
    return default
end
local function plugin_save(key, value)
    local plugin, svc = runtime.host, settings_service()
    if plugin and svc and type(svc.saveSetting) == "function" then return Safe.safe(svc.saveSetting, plugin, key, value) == true end
    return false
end
local function widget_shown(widget)
    if not widget then return false end
    local ok, shown = Safe.probe(function() return UIManager:isWidgetShown(widget) end)
    return ok and shown == true
end
local function release_bg()
    local bb = runtime.bg_bb
    runtime.bg_bb = nil; runtime.bg_from_saver = false
    if bb then Safe.safe(function()
        if type(bb.free) == "function" then bb:free() end
    end) end
end
local function capture_bg(from_saver)
    local ok, bb = Safe.probe(function()
        local Screen = require("device").screen
        if Screen and Screen.bb and type(Screen.bb.copy) == "function" then
            return Screen.bb:copy()
        end
    end)
    if ok and bb then
        release_bg()
        runtime.bg_bb = bb; runtime.bg_from_saver = from_saver == true
        return true
    end
    return false
end
local function watch_saver_paint(self)
    local w = self and self.screensaver_widget
    if w and widget_shown(w) then
        Repaint.on_after_paint(function()
            if runtime.enabled and runtime.hash ~= "" and widget_shown(w) then capture_bg(true) end
        end)
    end
end
local function install_show_guard()
    if runtime.show_guard_installed then return end
    if type(UIManager.show) ~= "function" then return end
    runtime.show_guard_installed = true
    runtime.orig_show = UIManager.show
    UIManager.show = function(self, widget, ...)
        if runtime.enabled and runtime.locked and runtime.lock_shown
            and not runtime.allow_saver_show and runtime.screen and widget ~= runtime.screen then
            local name = widget and (widget.name or widget.id) or "nil"
            Plog.dlog("pinlock", "popup_blocked name=%s", tostring(name))
            return
        end
        return runtime.orig_show(self, widget, ...)
    end
end
local function install_screensaver_guard()
    if runtime.saver_guard_installed then return end
    local ok, Screensaver = Safe.probe(require, "ui/screensaver")
    if not ok or type(Screensaver) ~= "table"
        or type(Screensaver.show) ~= "function"
        or type(Screensaver.close) ~= "function" then
        return
    end
    runtime.saver_guard_installed = true
    runtime.screensaver = Screensaver
    runtime.orig_saver_show = Screensaver.show
    runtime.orig_saver_close = Screensaver.close
    local orig_close = runtime.orig_saver_close
    Screensaver.close = function(self, ...)
        if runtime.enabled and runtime.hash ~= "" and runtime.locked and runtime.loaded then
            local w = self and self.screensaver_widget
            if w and widget_shown(w) then
                runtime.saver_held = true
                if not runtime.bg_from_saver then capture_bg(true) end
                Plog.dlog("pinlock", "saver sleep held for seamless wake")
                return false
            end
        end
        return orig_close(self, ...)
    end
    local orig_show = runtime.orig_saver_show
    Screensaver.show = function(self, ...)
        local pin_on = runtime.enabled and runtime.hash ~= "" and runtime.loaded
        -- 0.8.7：未开 PIN 也压制 Kindle 图片屏保绘制前的整屏刷白（与 PIN 守卫同源）。
        local suppress, screen = false
        Safe.safe(function()
            local dev = require("device")
            screen = dev and dev.screen
            suppress = screen and type(screen.refreshFull) == "function"
                and type(dev.isKindle) == "function" and dev:isKindle() == true
                and type(self.modeIsImage) == "function" and self:modeIsImage()
                and type(self.withBackground) == "function" and self:withBackground()
        end)
        local orig_refresh = suppress and screen.refreshFull or nil
        if suppress then screen.refreshFull = function() end end
        -- 0.7.107：PIN 页已显示时按休眠键，屏保本身必须放行（show_guard 只拦业务弹窗）。
        if pin_on then runtime.allow_saver_show = true end
        local ok_show, res = Safe.probe(orig_show, self, ...)
        if pin_on then runtime.allow_saver_show = false end
        if suppress then screen.refreshFull = orig_refresh end
        if not ok_show then Plog.dlogw("pinlock", "saver show fail err=%s", tostring(res)) end
        watch_saver_paint(self); return res
    end
end
local function close_held_screensaver()
    if not runtime.saver_held then return false end
    runtime.saver_held = false
    local saver = runtime.screensaver
    if not saver then return true end
    -- 0.7.107：唤醒保持的屏保不依赖 screensaver_delay（gesture/延时等非 disable 模式也必须立即释放）。
    local lock = saver.screensaver_lock_widget
    local w = saver.screensaver_widget
    Safe.safe(function()
        if lock then UIManager:close(lock) end
        if w then UIManager:close(w) end
        if type(saver.cleanup) == "function" then saver:cleanup() end
    end)
    return true
end
function M.reload(plugin)
    if plugin then runtime.host = plugin end
    install_screensaver_guard()
    local p = plugin or runtime.host
    if not p then return false end
    local hash = tostring(plugin_get(p, "pinlock_hash", "") or "")
    local salt = tostring(plugin_get(p, "pinlock_salt", "") or "")
    runtime.hash = hash
    runtime.salt = salt
    runtime.enabled = hash ~= "" and plugin_get(p, "pinlock_enabled", false) == true
    runtime.locked = runtime.enabled and plugin_get(p, "pinlock_locked", false) == true
    runtime.fail_count = math.max(0, tonumber(plugin_get(p, "pinlock_fail_count", 0)) or 0)
    runtime.cooldown_until = math.max(0, tonumber(plugin_get(p, "pinlock_cooldown_until", 0)) or 0)
    runtime.loaded = true
    return true
end
function M.setup(plugin)
    if plugin then runtime.host = plugin end
    install_show_guard()
    if plugin then M.reload(plugin) end
    if runtime.enabled and runtime.hash ~= "" and runtime.locked then
        Timer.cancel(M.BOOT_TIMER)
        Timer.after(M.BOOT_TIMER, 0.35, function()
            if runtime.enabled and runtime.locked then Safe.safe(function() M.show_lock() end) end
        end)
    end
end
function M.valid_pin(pin)
    if type(pin) ~= "string" then return false end
    local n = #pin
    return n >= M.MIN_LEN and n <= M.MAX_LEN and pin:match("^%d+$") ~= nil
end
local function random_salt()
    local bytes = {}
    local ok, f = Safe.probe(io.open, "/dev/urandom", "rb")
    if ok and f then
        local ok_read, data = Safe.safe(function() return f:read(16) end)
        Safe.safe(function() f:close() end)
        if ok_read and type(data) == "string" and #data >= 16 then
            for i = 1, 16 do
                bytes[#bytes + 1] = string.format("%02x", data:byte(i))
            end
            return table.concat(bytes)
        end
    end
    local entropy = table.concat({
        tostring(os.time()), tostring(os.clock()),
        tostring(math.random(100000, 999999)),
        tostring({}),
    }, "|")
    return sha2.sha256(entropy):sub(1, 32)
end
local function pin_digest(salt, pin)
    return sha2.sha256(tostring(salt) .. ":" .. tostring(pin))
end
function M.verify_pin(pin)
    if runtime.hash == "" or runtime.salt == "" then return false end
    if not M.valid_pin(pin) then return false end
    return pin_digest(runtime.salt, pin) == runtime.hash
end
local function persist_fail_state()
    plugin_save("pinlock_fail_count", runtime.fail_count)
    plugin_save("pinlock_cooldown_until", runtime.cooldown_until)
end
local function clear_fail_state()
    local changed = runtime.fail_count ~= 0 or runtime.cooldown_until ~= 0
    runtime.fail_count = 0
    runtime.cooldown_until = 0
    if changed then persist_fail_state() end
end
function M.set_pin(plugin, pin)
    if plugin then runtime.host = plugin end
    if not M.valid_pin(pin) then return false end
    local salt = random_salt()
    local hash = pin_digest(salt, pin)
    runtime.salt = salt
    runtime.hash = hash
    runtime.enabled = true
    runtime.loaded = true
    if runtime.screen and runtime.flow and runtime.flow.kind == "config" then
        runtime.locked = false
    end
    runtime.fail_count = 0
    runtime.cooldown_until = 0
    plugin_save("pinlock_salt", salt)
    plugin_save("pinlock_hash", hash)
    plugin_save("pinlock_enabled", true)
    plugin_save("pinlock_locked", runtime.locked)
    plugin_save("pinlock_fail_count", 0)
    plugin_save("pinlock_cooldown_until", 0)
    Plog.dlog("pinlock", "pin_set len=%d", #pin)
    return true
end
function M.set_enabled(plugin, on)
    if plugin then runtime.host = plugin end
    if on == true and runtime.hash == "" then return false end
    runtime.enabled = on == true
    if not runtime.enabled then runtime.locked = false end
    plugin_save("pinlock_enabled", runtime.enabled)
    plugin_save("pinlock_locked", runtime.locked)
    Plog.dlog("pinlock", "enabled=%s", tostring(runtime.enabled))
    return true
end
function M.clear_failures()
    clear_fail_state()
end
function M.cooldown_remaining()
    if runtime.cooldown_until <= 0 then return 0 end
    local now = os.time()
    if now >= runtime.cooldown_until then
        local had = runtime.cooldown_until
        local had_fail = runtime.fail_count
        runtime.cooldown_until = 0
        runtime.fail_count = 0
        if had ~= 0 or had_fail ~= 0 then persist_fail_state() end
        return 0
    end
    return math.ceil(runtime.cooldown_until - now)
end
local function record_failure()
    runtime.fail_count = (runtime.fail_count or 0) + 1
    if runtime.fail_count >= M.MAX_ATTEMPTS then
        runtime.fail_count = 0
        runtime.cooldown_until = os.time() + M.COOLDOWN_SECONDS
        persist_fail_state()
        return true
    end
    persist_fail_state()
    return false
end
local function cooldown_text(remaining)
    return T(_("尝试次数过多，请 %1 秒后再试"), tostring(remaining or M.COOLDOWN_SECONDS))
end
local function wrong_text(cooling)
    if cooling then return cooldown_text(M.COOLDOWN_SECONDS) end
    local left = math.max(0, M.MAX_ATTEMPTS - runtime.fail_count)
    return T(_("密码错误，还可尝试 %1 次"), tostring(left))
end
local function status_for_flow(flow)
    if runtime.status ~= "" then return runtime.status end
    local rem = M.cooldown_remaining()
    if rem > 0 then return cooldown_text(rem) end
    return ""
end
local function input_display(flow)
    if runtime.input == "" then return tostring((flow and flow.prompt) or _("输入密码")) end
    local dots = {}
    for _i = 1, #runtime.input do dots[#dots + 1] = "●" end
    return table.concat(dots, " ")
end
local function refresh_screen()
    local flow, screen = runtime.flow, runtime.screen
    if not flow or not screen or not screen.update_view then return end
    runtime.status = status_for_flow(flow)
    local cancelable = flow.kind == "config"
    screen:update_view{
        title = flow.title, prompt = flow.prompt,
        input = input_display(flow), placeholder = runtime.input == "",
        status = runtime.status or " ", cancelable = cancelable,
    }
end
local function cancel_cooldown_timer()
    Timer.cancel(M.COOLDOWN_TIMER)
end
local function arm_cooldown_timer()
    cancel_cooldown_timer()
    local function tick()
        if not runtime.flow then return end
        local rem = M.cooldown_remaining()
        if rem > 0 then
            runtime.status = cooldown_text(rem)
            refresh_screen()
            Timer.after(M.COOLDOWN_TIMER, 1, tick)
        else
            runtime.status = ""
            refresh_screen()
        end
    end
    if M.cooldown_remaining() > 0 then
        Timer.after(M.COOLDOWN_TIMER, 1, tick)
    end
end
local function close_toasts()
    local stack = UIManager._window_stack
    if type(stack) ~= "table" then return end
    local copy = {}
    for i = 1, #stack do copy[i] = stack[i] end
    for i = 1, #copy do
        local w = copy[i] and copy[i].widget
        if w and w.toast then Safe.safe(function() UIManager:close(w) end) end
    end
end
local function close_screen(notify_cancel, mode)
    local screen, flow = runtime.screen, runtime.flow
    cancel_cooldown_timer()
    runtime.screen = nil
    runtime.flow = nil
    runtime.lock_shown = false
    runtime.input = ""
    runtime.status = ""
    if screen then
        if mode == "silent" then
            Safe.safe(function() UIManager:close(screen) end)
        else
            Safe.safe(function() Repaint.close(screen, mode or Repaint.panel_mode()) end)
        end
    end
    if notify_cancel and flow and type(flow.on_done) == "function" then
        Safe.safe(flow.on_done, false)
    end
end
local function create_screen(flow)
    local screen = ScreenClass:new{
        title = flow.title, prompt = flow.prompt,
        input_text = input_display(flow), input_placeholder = runtime.input == "",
        status_text = runtime.status or " ", bg_bb = runtime.bg_bb,
        cancelable = flow.kind == "config",
        schedule_release = function(screen, key_btn, delay, fn)
            Timer.after(Timer.key_for(key_btn, "press"), delay, fn)
        end,
        cancel_release = function(screen, key_btn)
            Timer.cancel(Timer.key_for(key_btn, "press"))
        end,
        on_key = function(ch) M._on_digit(ch) end,
        on_clear = function() M._on_clear() end,
        on_delete = function() M._on_delete() end,
        on_confirm = function() M._on_confirm() end,
        on_cancel = function()
            if runtime.flow and runtime.flow.kind == "config" then close_screen(true) end
        end,
    }
    runtime.screen = screen
    return screen
end
local function show_screen(flow)
    if runtime.screen then close_screen(false) end
    if not runtime.bg_bb then capture_bg() end
    runtime.flow = flow
    runtime.status = status_for_flow(flow)
    local screen = create_screen(flow)
    runtime.lock_shown = (flow.kind == "unlock")
    if flow.kind == "unlock" then close_toasts() end
    local mode = "full"
    local region = nil
    -- 0.7.106：唤醒整屏 full 刷新 PIN 页（壁纸背景 + 卡片一起），消除局部残影/灰块。
    Safe.safe(function() UIManager:show(screen, mode, region) end)
    arm_cooldown_timer()
end
function M.show_lock()
    if not (runtime.enabled and runtime.hash ~= "") then
        runtime.locked = false
        return false
    end
    runtime.locked = true
    if runtime.screen and runtime.flow and runtime.flow.kind == "unlock"
        and widget_shown(runtime.screen) then
        runtime.lock_shown = true
        Repaint.setDirty(runtime.screen, "full")
        return true
    end
    if runtime.screen then close_screen(false) end
    runtime.input = ""
    runtime.status = ""
    local flow = {
        kind = "unlock", title = _("输入密码"), prompt = _("输入密码"),
    }
    show_screen(flow)
    Plog.dlog("pinlock", "shown purpose=unlock")
    return true
end
function M.open_setup(plugin, opts)
    opts = opts or {}
    if plugin then runtime.host = plugin end
    if runtime.locked then
        M.show_lock()
        return false
    end
    local after = opts.after_verify or "set"
    if (after == "disable" or after == "enable") and runtime.hash == "" then return false end
    runtime.input = ""
    runtime.status = ""
    local title = opts.title
    if not title then
        if after == "disable" then title = _("关闭密码锁屏")
        elseif after == "enable" then title = _("开启密码锁屏")
        else title = runtime.hash ~= "" and _("修改密码") or _("设置密码") end
    end
    local flow = {
        kind = "config", after_verify = after, on_done = opts.on_done,
        stage = (runtime.hash ~= "") and "old" or "new",
        pending = nil, cancelable = true, title = title,
    }
    if flow.stage == "old" then
        flow.prompt = _("请输入当前密码")
    else
        flow.prompt = _("请输入 4-8 位数字新密码")
    end
    if runtime.screen then close_screen(false) end
    show_screen(flow)
    Plog.dlog("pinlock", "setup_open after=%s stage=%s", tostring(after), tostring(flow.stage))
    return true
end
function M._on_digit(d)
    local flow = runtime.flow
    if not flow then return end
    local rem = M.cooldown_remaining()
    if rem > 0 then
        runtime.status = cooldown_text(rem)
        refresh_screen()
        arm_cooldown_timer()
        return
    end
    if #runtime.input >= M.MAX_LEN then
        runtime.status = T(_("最多输入 %1 位数字"), tostring(M.MAX_LEN))
        refresh_screen()
        return
    end
    runtime.input = runtime.input .. tostring(d or "")
    runtime.status = ""
    refresh_screen()
end
function M._on_clear()
    if not runtime.flow then return end
    if M.cooldown_remaining() > 0 then
        runtime.status = cooldown_text(M.cooldown_remaining())
        refresh_screen()
        return
    end
    runtime.input = ""
    runtime.status = ""
    refresh_screen()
end
function M._on_delete()
    if not runtime.flow then return end
    if M.cooldown_remaining() > 0 then
        runtime.status = cooldown_text(M.cooldown_remaining())
        refresh_screen()
        return
    end
    if #runtime.input > 0 then
        runtime.input = runtime.input:sub(1, -2)
    end
    runtime.status = ""
    refresh_screen()
end
local function finish_config_after_verify(flow, on_done)
    local after = flow.after_verify or "set"
    if after == "set" then
        clear_fail_state()
        flow.stage = "new"
        flow.pending = nil
        runtime.input = ""
        runtime.status = ""
        flow.prompt = _("请输入 4-8 位数字新密码")
        refresh_screen()
        return
    end
    if after == "disable" then
        M.set_enabled(runtime.host, false)
    elseif after == "enable" then
        M.set_enabled(runtime.host, true)
    end
    clear_fail_state()
    close_screen(false)
    release_bg()
    if type(on_done) == "function" then Safe.safe(on_done, true, after) end
end
local function unlock_success()
    runtime.locked = false
    clear_fail_state()
    plugin_save("pinlock_locked", false)
    local screen = runtime.screen
    cancel_cooldown_timer()
    runtime.screen = nil
    runtime.flow = nil
    runtime.lock_shown = false
    runtime.input = ""
    runtime.status = ""
    local held = runtime.saver_held
    if held then
        if screen then
            Safe.safe(function() UIManager:close(screen) end)
        end
        close_held_screensaver()
        Safe.safe(function() Repaint.setDirty("all", "full") end)
    elseif screen then
        Safe.safe(function() Repaint.close(screen, Repaint.panel_mode()) end)
    end
    release_bg()
    Plog.dlog("pinlock", "unlocked held=%s", tostring(held))
end
local function handle_wrong_pin(flow)
    local cooling = record_failure()
    runtime.input = ""
    runtime.status = wrong_text(cooling)
    refresh_screen()
    arm_cooldown_timer()
    Plog.dlog("pinlock", "verify_fail cooling=%s fail_count=%s",
        tostring(cooling), tostring(runtime.fail_count))
end
function M._on_confirm()
    local flow = runtime.flow
    if not flow then return end
    local rem = M.cooldown_remaining()
    if rem > 0 then
        runtime.status = cooldown_text(rem)
        refresh_screen()
        arm_cooldown_timer()
        return
    end
    local pin = runtime.input
    if #pin < M.MIN_LEN or #pin > M.MAX_LEN or not pin:match("^%d+$") then
        runtime.status = T(_("请输入 %1-%2 位数字密码"), tostring(M.MIN_LEN), tostring(M.MAX_LEN))
        refresh_screen()
        return
    end
    if flow.kind == "unlock" then
        if M.verify_pin(pin) then
            unlock_success()
        else
            handle_wrong_pin(flow)
        end
        return
    end
    if flow.kind ~= "config" then return end
    if flow.stage == "old" then
        if M.verify_pin(pin) then
            finish_config_after_verify(flow, flow.on_done)
        else
            handle_wrong_pin(flow)
        end
    elseif flow.stage == "new" then
        flow.pending = pin
        flow.stage = "confirm"
        runtime.input = ""
        runtime.status = ""
        flow.prompt = _("请再次输入新密码")
        refresh_screen()
    elseif flow.stage == "confirm" then
        if pin == flow.pending then
            local on_done = flow.on_done
            local ok_save = M.set_pin(runtime.host, pin)
            close_screen(false)
            release_bg()
            if ok_save then
                if type(on_done) == "function" then Safe.safe(on_done, true, "set") end
            end
        else
            flow.stage = "new"
            flow.pending = nil
            runtime.input = ""
            runtime.status = _("两次输入不一致，请重新输入")
            flow.prompt = _("请输入 4-8 位数字新密码")
            refresh_screen()
        end
    end
end
function M.on_suspend()
    if not (runtime.enabled and runtime.hash ~= "") then
        Plog.dlog("pinlock", "suspend skip enabled=0")
        return false
    end
    if runtime.screen then
        local kind = runtime.flow and runtime.flow.kind or ""
        local mode = nil
        if runtime.saver_held then
            mode = "full"
        elseif runtime.screensaver and runtime.screensaver.screensaver_widget
            and widget_shown(runtime.screensaver.screensaver_widget) then
            mode = "silent"
        end
        close_screen(kind == "config", mode)
    end
    if not runtime.saver_held and not runtime.bg_from_saver then release_bg() end
    runtime.locked = true
    plugin_save("pinlock_locked", true)
    Plog.dlog("pinlock", "suspend locked=1")
    return true
end
function M.on_resume()
    if runtime.enabled and runtime.hash ~= "" and runtime.locked then
        local already = runtime.screen and runtime.flow and runtime.flow.kind == "unlock"
            and widget_shown(runtime.screen)
        if not already and not runtime.bg_bb then capture_bg(true) end
        local ok = M.show_lock()
        Plog.dlog("pinlock", "resume show=%s bg=%s held=%s", tostring(ok),
            tostring(runtime.bg_bb ~= nil), tostring(runtime.saver_held))
        return ok
    end
    return false
end
function M.lock_now()
    local ok = M.on_suspend()
    if ok then M.show_lock() end
    return ok
end
function M.is_locked()
    return runtime.enabled and runtime.locked == true
end
function M.is_enabled()
    return runtime.enabled == true
end
function M.has_pin()
    return runtime.hash ~= "" and runtime.salt ~= ""
end
function M.ui_state()
    if not (runtime.hash ~= "" and runtime.salt ~= "") then
        return {
            lock_value = _("未设置"), change_value = _("设置"),
            lock_enabled = false, has_pin = false,
        }
    end
    return {
        lock_value = runtime.enabled and _("开启") or _("关闭"),
        change_value = _("修改"),
        lock_enabled = runtime.enabled == true, has_pin = true,
    }
end
function M.debug_state()
    return {
        enabled = runtime.enabled == true,
        has_pin = runtime.hash ~= "" and runtime.salt ~= "",
        locked = runtime.locked == true,
        lock_shown = runtime.lock_shown == true,
        flow_kind = runtime.flow and runtime.flow.kind or "",
        flow_stage = runtime.flow and runtime.flow.stage or "",
        fail_count = runtime.fail_count or 0,
        cooldown = M.cooldown_remaining(),
        has_bg = runtime.bg_bb ~= nil,
        saver_held = runtime.saver_held == true,
        saver_guard = runtime.saver_guard_installed == true,
    }
end
return M
