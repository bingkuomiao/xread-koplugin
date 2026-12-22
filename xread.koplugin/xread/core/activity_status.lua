-- 操作状态通道（进程内单例）：把「更新中/同步中/缓存中/下载中…」显示在首页 header
-- sync_text 与正文快捷面板 sync_label；只改文字不重建控件，空闲回落 base。
-- 纯显示通道，失败提示仍走 showInfo；状态至少亮 MIN_HOLD 秒，避免一闪而过。
local Safe = require("xread.core.err").scope("activitystatus")
local _ = require("gettext")
local UIManager = require("ui/uimanager")
local Device = require("device")
local M = {}
-- 操作状态最短展示时长（秒）。到点前 clear 只取消「逻辑状态」，显示仍保留。
local MIN_HOLD = 1.2
local current        -- 当前操作状态文字，nil = 空闲
local base           -- 连接状态文字（已连接 / 已断开 / 连接中）
local network_ready  -- 网络是否联通：true=已连接，false=已断开/连接中，nil=未知
local set_time       -- 最近一次「从空闲进入操作态」的墙钟时间
local clear_timer    -- 待执行的延迟清除（最短时长未到时排队）
local home_updater   -- 首页层注入的顶栏原地更新回调（依赖倒置，避免 core 反向依赖 home）
local function now()
    local ok, socket = Safe.probe(require, "socket")
    if ok and socket and socket.gettime then return socket.gettime() end
    return os.time()
end
local function cancel_clear_timer()
    if clear_timer then
        Safe.safe(function() UIManager:unschedule(clear_timer) end)
        clear_timer = nil
    end
end
--- 首页层注册「原地更新顶栏」回调；core 不感知具体页面模块。
function M.set_home_updater(fn)
    home_updater = type(fn) == "function" and fn or nil
end
local function home_update(text)
    if type(home_updater) ~= "function" then return end
    Safe.safe(home_updater, { sync_text = text })
end
local function reader_update(text)
    local ok, SHARED = Safe.probe(require, "xread.core.shared")
    if not ok or not SHARED then return end
    local panel = SHARED.panel
    if not panel or not panel.opts then return end
    local header = panel.opts.header
    if not header then return end
    local changed = tostring(header.sync_label or "") ~= tostring(text or "")
    header.sync_label = text
    -- 面板收起时绝不 updateFromOptions：它会把 closed 置回 false、把面板“复活”，
    -- 导致后台任务期间工具栏反复拦截点击（点了没反应）。收起时只更新文本即可。
    if changed and not panel.closed and type(panel.updateFromOptions) == "function" then
        Safe.safe(panel.updateFromOptions, panel, panel.opts)
    end
end
local function effective()
    -- 网络未联通（已断开 / 连接中）优先级最高：一切操作都建立在网络联通之上，
    -- 断网时再显示「下载中/同步中」毫无意义，必须先把「已断开」亮给用户。
    if network_ready == false then
        if base and base ~= "" then return base end
    end
    if current and current ~= "" then return current end
    if base and base ~= "" then return base end
    return nil
end
--- 显示一个操作状态；重复设置同一文字不重绘。
function M.set(text)
    text = text and tostring(text) or nil
    local was_pending = clear_timer ~= nil
    -- 新的操作开始：先撤销上一次「未到最短时长」的待清除。
    cancel_clear_timer()
    if current == text then
        -- 有未到点的待清除说明刚结束一波、现在又来一波同名操作：重新计时，
        -- 否则新操作会沿用旧时间、下一次 clear 立刻回落，又是一闪而过。
        if was_pending and text ~= nil then set_time = now() end
        return
    end
    if current == nil and text ~= nil then set_time = now() end
    current = text
    local value = effective()
    if value ~= nil then
        home_update(value)
        reader_update(value)
    end
end
--- 清除操作状态，回落到正常连接状态。
--- 若距 set 不足 MIN_HOLD，显示保持当前状态，排一个到点才真正清除的重绘，
--- 让「下载中/缓存中/同步中」至少亮 MIN_HOLD 秒；期间的新 set 会取消这次延迟。
function M.clear()
    if current == nil then return end
    local elapsed = set_time and (now() - set_time) or MIN_HOLD
    local remain = MIN_HOLD - elapsed
    if remain > 0.02 then
        if not clear_timer then
            clear_timer = function()
                clear_timer = nil
                current = nil
                set_time = nil
                local value = effective()
                if value ~= nil then
                    home_update(value)
                    reader_update(value)
                end
            end
            Safe.safe(function() UIManager:scheduleIn(remain, clear_timer) end)
        end
        -- 保持 current 与显示，直到到点回落（最短展示时长）。
        return
    end
    cancel_clear_timer()
    current = nil
    set_time = nil
    local value = effective()
    if value ~= nil then
        home_update(value)
        reader_update(value)
    end
end
--- 连接状态的唯一文案出口（0.6.278）：文案与联通标志必须成对产生。
--- 各处自己拼 _("已连接") / _("已断开")，文案一改（加后缀、加耗时）就和布尔脱钩。
function M.statusText(ready)
    if ready == true then return _("已连接") end
    if ready == false then return _("已断开") end
    return M.statusPending()
end
--- 从未探测过时的占位文案（首页 header 用）。
function M.statusPending()
    return _("连接中")
end
--- 进入「连接中」（0.7.14）：地址刚改/刚解除冷却、探活还没结论时用。
--- 与 setBase 的区别是联通标志回到「未知」(nil)：上一轮可能是「已断开」，
--- 直接沿用 false 会让随后的后台操作状态（同步中/缓存中）继续被压住，
--- 用户看到的就是「地址都改好了还是死死一个已断开」。文案与标志仍然成对产生。
function M.setConnecting()
    local text = M.statusPending()
    if base == text and network_ready == nil then return end
    base, network_ready = text, nil
    local value = effective()
    if value ~= nil then
        home_update(value)
        reader_update(value)
    end
end
--- 更新连接状态（已连接 / 已断开 / 连接中）。
--- ready：网络是否联通（true=已连接，false=已断开/连接中），**必填**。
--- 0.6.278 起不再按显示文案反推联通性：原来拿「已连接」这四个字去反推布尔，
--- 只要文案多一个字，网络门控就静默失效（断网时仍显示「下载中」）。
--- 漏传时保留原标志不动，只留一条诊断日志。
--- 联通性变化必须立即推送：断网要立刻盖过正在显示的「下载中/同步中」，
--- 复网也要立刻让被压住的操作状态重新显示。否则会停在过期状态。
function M.setBase(text, ready)
    if ready == nil then
        Safe.safe(function() require("xread.core.plog").dlog("activity_setbase", "missing_ready") end)
        text = text and tostring(text) or M.statusPending()
    else
        text = text and tostring(text) or M.statusText(ready)
    end
    local old_ready, old_base = network_ready, base
    local next_ready
    if ready == nil then
        next_ready = nil
    else
        next_ready = ready and true or false
    end
    local connectivity_changed = (next_ready ~= old_ready)
    local text_changed = (old_base ~= text)
    if not connectivity_changed and not text_changed then return end
    base, network_ready = text, next_ready
    -- 连通标志或文案有变化都必须立即推送；未知状态不能沿用旧的 true/false。
    if connectivity_changed or text_changed or current == nil or network_ready == false then
        local value = effective()
        if value ~= nil then
            home_update(value)
            reader_update(value)
        end
    end
end
--- 静默同步连接状态与联通标志（不触发重绘）。
--- 首页重建时 sync_text 由 opts 直接渲染，这里只保证通道内部的 network_ready
--- 与之保持一致，避免随后有后台操作时用过期标志判断优先级。「连接中」按未联通处理。
function M.setQuiet(text, ready)
    text = text and tostring(text) or nil
    base = text
    if ready == nil then
        network_ready = nil
    else
        network_ready = ready and true or false
    end
end
--- 强制把当前有效状态推送到两处（新建工具栏后调用，避免 setBase 短路漏推）。
function M.refresh()
    local value = effective()
    if value ~= nil then
        home_update(value)
        reader_update(value)
    end
end
function M.get()
    return current
end
-- ---------- 顶栏设备状态（0.7.65）：Wi-Fi 名称 / 实际电量 ----------
-- 首页 header 与正文顶栏共用这一份读数：
--   * Wi-Fi：KOReader NetworkMgr:getCurrentNetwork()（Kindle 上读 lipc
--     com.lab126.wifid 的 currentEssid，返回 { ssid = "..." }）；
--   * 电量：PowerDevice:getCapacity()（Kindle 上读 com.lab126.powerd battLevel，
--     或对应 sysfs；KOReader 内部已做 60s 缓存）。
-- 拿不到硬件/接口时给可读兜底（未连接 / --%），静默失败，绝不把异常抛到界面。
local BATTERY_PATHS = {
    "/sys/class/power_supply/max77796-battery/capacity",
    "/sys/class/power_supply/bd71827_bat/capacity",
    "/sys/class/power_supply/bd7181x_bat/capacity",
    "/sys/devices/system/yoshi_battery/yoshi_battery0/battery_capacity",
    "/sys/devices/system/wario_battery/wario_battery0/battery_capacity",
    "/sys/devices/system/luigi_battery/luigi_battery0/battery_capacity",
}
local function read_battery_sysfs()
    for _, path in ipairs(BATTERY_PATHS) do
        local f = io.open(path, "r")
        if f then
            local v = tonumber((f:read("*l") or ""):match("%d+"))
            f:close()
            if v then return v end
        end
    end
    return nil
end
local function clip_utf8(text, max_chars)
    local s = tostring(text or ""):gsub("[\r\n]+", " ")
    local count, i, len = 0, 1, #s
    while i <= len do
        local b = s:byte(i) or 0
        local size = b < 0x80 and 1 or (b < 0xE0 and 2 or (b < 0xF0 and 3 or 4))
        count = count + 1
        if count > max_chars then return s:sub(1, i - 1) .. "…" end
        i = i + size
    end
    return s
end
--- 电池电量文案："NN%"；读不到时 "--%"。
function M.battery_text()
    local level
    Safe.probe(function()
        if Device and Device.hasBattery and Device:hasBattery() then
            local powerd = Device.getPowerDevice and Device:getPowerDevice() or nil
            if powerd and powerd.getCapacity then level = powerd:getCapacity() end
        end
    end)
    level = tonumber(level)
    if not level or level ~= level or level < 0 or level > 100 then
        Safe.probe(function() level = tonumber(read_battery_sysfs()) end)
    end
    if not level or level ~= level then return "--%" end
    local pct = math.floor(level + 0.5)
    if pct < 0 then pct = 0 elseif pct > 100 then pct = 100 end
    return tostring(pct) .. "%"
end
--- Wi-Fi 状态文案：优先当前连接 SSID，其次「已连接」/「未连接」。
function M.wifi_status()
    local text, connected = _("未连接"), false
    Safe.probe(function()
        local NetworkMgr = require("ui/network/manager")
        local on = NetworkMgr.isWifiOn and NetworkMgr:isWifiOn() or false
        if not on then return end
        local nw = NetworkMgr.getCurrentNetwork and NetworkMgr:getCurrentNetwork() or nil
        local ssid = type(nw) == "table" and nw.ssid or nil
        if type(ssid) == "string" and ssid ~= "" then
            text, connected = clip_utf8(ssid, 14), true
            return
        end
        if NetworkMgr.isConnected and NetworkMgr:isConnected() then
            text, connected = _("已连接"), true
        end
    end)
    return text, connected
end
--- 顶栏一次取全：{ wifi_text, wifi_connected, battery_text }。
function M.device_status()
    local wifi_text, wifi_connected = M.wifi_status()
    return {
        wifi_text = wifi_text,
        wifi_connected = wifi_connected,
        battery_text = M.battery_text(),
    }
end
--- 本机网络明细（0.7.66）：{ on, connected, ssid, iface, ipv4, mac }。
--- 给顶栏 Wi-Fi 图标的弹窗用：SSID 走 NetworkMgr（Kindle 读 lipc），
--- 接口/IP/MAC 走 KOReader 的 ffi/netinfo；任一步读不到都静默留空，绝不抛异常。
function M.wifi_info()
    local info = { on = false, connected = false, ssid = "", iface = "", ipv4 = "", mac = "" }
    Safe.probe(function()
        local NetworkMgr = require("ui/network/manager")
        info.on = NetworkMgr.isWifiOn and NetworkMgr:isWifiOn() or false
        info.connected = NetworkMgr.isConnected and NetworkMgr:isConnected() or false
        local nw = NetworkMgr.getCurrentNetwork and NetworkMgr:getCurrentNetwork() or nil
        if type(nw) == "table" and type(nw.ssid) == "string" then info.ssid = nw.ssid end
    end)
    Safe.probe(function()
        local NetInfo = require("ffi/netinfo")
        local ni = NetInfo:new()
        Safe.safe(function()
            for _, iface in ipairs(ni:retrieve() or {}) do
                if iface.wireless then
                    info.iface = tostring(iface.name or "")
                    info.ipv4 = tostring(iface.ipv4 or "")
                    info.mac = tostring(iface.mac or "")
                    if info.ssid == "" and type(iface.ssid) == "string" then info.ssid = iface.ssid end
                    break
                end
            end
        end)
        Safe.safe(function() ni:free() end)
    end)
    return info
end
-- ---------- 前光能力 / 亮度 / 开关（原 menus/frontlight 并入） ----------
local fl_last_level
local function fl_clamp(v, lo, hi)
    v = tonumber(v) or lo
    return v < lo and lo or (v > hi and hi or v)
end
--- 返回前光状态 { powerd, min, max, value, on }，不支持/异常返回 nil。
function M.frontlight_state()
    local ok, st = Safe.safe(function()
        if not Device or type(Device.hasFrontlight) ~= "function" or not Device:hasFrontlight() then return nil end
        local p = type(Device.getPowerDevice) == "function" and Device:getPowerDevice() or nil
        if not p then return nil end
        local lo, hi = tonumber(p.fl_min), tonumber(p.fl_max)
        if not lo or not hi or hi <= lo then return nil end
        if type(p.frontlightIntensity) ~= "function" or type(p.setIntensity) ~= "function" then return nil end
        local value = fl_clamp(p:frontlightIntensity(), lo, hi)
        local on
        if type(p.isFrontlightOn) == "function" then
            local ok_on, v = Safe.safe(function() return p:isFrontlightOn() end)
            if ok_on then on = v and true or false end
        end
        if on == nil then on = value > lo end
        if on and value > lo then fl_last_level = value end
        return { powerd = p, min = lo, max = hi, value = value, on = on }
    end)
    return ok and st or nil
end
function M.frontlight_is_on(st)
    st = type(st) == "table" and st or M.frontlight_state()
    return type(st) == "table" and st.on == true
end
--- 设置亮度；返回实际生效值（失败 false），目标夹到 [min, max]。
function M.frontlight_set(st, target)
    if type(st) ~= "table" or not st.powerd then return false end
    local lo, hi = tonumber(st.min) or 0, tonumber(st.max) or 100
    if hi <= lo then return false end
    local value = math.floor((tonumber(target) or lo) + 0.5)
    value = value < lo and lo or (value > hi and hi or value)
    local ok, actual = Safe.safe(function()
        st.powerd:setIntensity(value)
        if type(st.powerd.updateResumeFrontlightState) == "function" then st.powerd:updateResumeFrontlightState() end
        return tonumber(st.powerd:frontlightIntensity()) or value
    end)
    if not ok then return false end
    actual = fl_clamp(actual, lo, hi)
    st.value, st.on = actual, actual > lo
    if st.on then fl_last_level = actual end
    return actual
end
--- 打开/关闭前光；返回切换后是否开启，不支持或失败返回 nil。
function M.frontlight_toggle()
    local st = M.frontlight_state()
    if not st then return nil end
    local p, lo, hi = st.powerd, st.min, st.max
    local target = fl_last_level
    if not target or target <= lo or target > hi then
        target = math.min(hi, lo + math.max(1, math.floor((hi - lo) * .25 + 0.5)))
    end
    local ok, on = Safe.safe(function()
        if st.on then
            if type(p.turnOffFrontlight) == "function" then
                if p:turnOffFrontlight() == false then return nil end
            else p:setIntensity(lo) end
        elseif type(p.turnOnFrontlight) == "function" then
            if p:turnOnFrontlight() == false then p:setIntensity(target) end
        else p:setIntensity(target) end
        if type(p.updateResumeFrontlightState) == "function" then p:updateResumeFrontlightState() end
        return not st.on
    end)
    if not ok then return nil end
    return on
end
return M
