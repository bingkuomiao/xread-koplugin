-- xread/menus/pinlock_state.lua — 0.8.60：PIN 校验、加盐、失败冷却状态机。
local sha2 = require("ffi/sha2"); local _ = require("gettext"); local T = require("ffi/util").template
local M = {}; function M.setup(deps)
    local runtime, plugin_save, Safe, Plog = deps.runtime, deps.plugin_save, deps.Safe, deps.Plog
    local MIN_LEN, MAX_LEN, MAX_ATTEMPTS, COOLDOWN_SECONDS = deps.MIN_LEN, deps.MAX_LEN, deps.MAX_ATTEMPTS, deps.COOLDOWN_SECONDS
function M.valid_pin(pin)
    if type(pin) ~= "string" then return false end
    local n = #pin
    return n >= MIN_LEN and n <= MAX_LEN and pin:match("^%d+$") ~= nil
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
    if runtime.fail_count >= MAX_ATTEMPTS then
        runtime.fail_count = 0
        runtime.cooldown_until = os.time() + COOLDOWN_SECONDS
        persist_fail_state()
        return true
    end
    persist_fail_state()
    return false
end
local function cooldown_text(remaining)
    return T(_("尝试次数过多，请 %1 秒后再试"), tostring(remaining or COOLDOWN_SECONDS))
end
local function wrong_text(cooling)
    if cooling then return cooldown_text(COOLDOWN_SECONDS) end
    local left = math.max(0, MAX_ATTEMPTS - runtime.fail_count)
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
    M.clear_fail_state, M.record_failure = clear_fail_state, record_failure
    M.cooldown_text, M.wrong_text = cooldown_text, wrong_text
    M.status_for_flow, M.input_display = status_for_flow, input_display
    return M
end
return M
