-- xread.koplugin/xread/core/perf.lua
local Safe = require("xread.core.err").scope("perf")
local Timer = require("xread.core.timer")
local M = {}
local function enabled()
    return os.getenv("XREAD_PERF") == "1"
end
local function now()
    local ok, socket = Safe.probe(require, "socket")
    if ok and socket and socket.gettime then return socket.gettime() end
    return os.clock()
end
local function emit(fmt, ...)
    local ok, line = Safe.safe(string.format, fmt, ...)
    if not ok then return end
    print("[XREAD_PERF] " .. line)
    Safe.safe(function() io.stdout:flush() end)
end
M.paint = { ui = 0, full = 0, partial = 0, flush = 0 }
local function installPaintCounter()
    local ok, UIManager = Safe.probe(require, "ui/uimanager")
    if not ok or not UIManager or UIManager._xread_perf_patched then return end
    UIManager._xread_perf_patched = true
    local orig = UIManager.setDirty
    if type(orig) ~= "function" then return end
    UIManager.setDirty = function(self, widget, mode, ...)
        local m = mode or "ui"
        if m == "full" then
            M.paint.full = M.paint.full + 1
        elseif m == "partial" then
            M.paint.partial = M.paint.partial + 1
        else
            M.paint.ui = M.paint.ui + 1
        end
        return orig(self, widget, mode, ...)
    end
    local orig_flush = UIManager.forceRePaint
    if type(orig_flush) == "function" then
        UIManager.forceRePaint = function(self, ...)
            M.paint.flush = M.paint.flush + 1
            return orig_flush(self, ...)
        end
    end
end
function M.reset_paint()
    M.paint.ui, M.paint.full = 0, 0
    M.paint.partial, M.paint.flush = 0, 0
end
local function paint_suffix()
    return string.format("ui=%d full=%d partial=%d flush=%d",
        M.paint.ui, M.paint.full, M.paint.partial, M.paint.flush)
end
local started = {}
M.current = "-"
M.current_at = 0
local PHASE_TTL = 5
local function phase_now()
    if M.current == "-" then return "-" end
    if (now() - (M.current_at or 0)) > PHASE_TTL then return "-" end
    return tostring(M.current)
end
function M.on() return enabled() end
function M.begin(key)
    if not enabled() then return end
    installPaintCounter()
    started[key] = now()
    M.current = tostring(key)
    M.current_at = now()
end
function M.finish(key, note)
    if not enabled() then return end
    local s = started[key]
    if not s then return end
    started[key] = nil
    if M.current == tostring(key) then
        M.current = "-"
        M.current_at = 0
    end
    emit("%s ms=%.1f mem_kb=%.0f %s %s", tostring(key), (now() - s) * 1000,
        collectgarbage("count"), paint_suffix(), note and tostring(note) or "")
end
function M.mark(name, note)
    if not enabled() then return end
    installPaintCounter()
    emit("%s t=%.3f mem_kb=%.0f %s %s", tostring(name), now(),
        collectgarbage("count"), paint_suffix(), note and tostring(note) or "")
end
local sums = {}
function M.now_ms()
    if not enabled() then return 0 end
    return now() * 1000
end
function M.add(key, ms, note)
    if not enabled() then return end
    local s = sums[key]
    if not s then
        s = { n = 0, total = 0, last = nil }
        sums[key] = s
    end
    ms = tonumber(ms) or 0
    s.n = s.n + 1
    s.total = s.total + ms
    s.last = note or s.last
end
function M.seg(key)
    if not enabled() then return function() end end
    local k = tostring(key)
    local last = now()
    return function(name, note)
        local t = now()
        M.add(k .. "." .. tostring(name), (t - last) * 1000, note)
        last = t
    end
end
function M.flush(key, note)
    if not enabled() then return end
    local s = sums[key]
    if not s then return end
    sums[key] = nil
    local avg = s.n > 0 and (s.total / s.n) or 0
    emit("%s n=%d ms=%.1f avg=%.1f mem_kb=%.0f %s %s", tostring(key), s.n,
        s.total, avg, collectgarbage("count"), paint_suffix(),
        note and tostring(note) or (s.last and tostring(s.last) or ""))
end
function M.flush_parts(prefix, note)
    if not enabled() then return end
    local p = tostring(prefix)
    local parts, total = {}, 0
    for k, s in pairs(sums) do
        if k:sub(1, #p) == p then
            parts[#parts + 1] = { name = k:sub(#p + 1), ms = s.total }
            total = total + s.total
            sums[k] = nil
        end
    end
    if #parts == 0 then return end
    table.sort(parts, function(a, b) return a.ms > b.ms end)
    local out = {}
    for _, it in ipairs(parts) do
        out[#out + 1] = string.format("%s=%.1f", it.name, it.ms)
    end
    emit("%s n=%d sum=%.1f mem_kb=%.0f %s %s", p, #parts, total,
        collectgarbage("count"), paint_suffix(), table.concat(out, " "))
    if note then emit("%s note=%s", p, tostring(note)) end
end
local _watching = false
function M.watchdog(threshold_ms)
    if not enabled() or _watching then return end
    local ok_ui, UIManager = Safe.probe(require, "ui/uimanager")
    if not ok_ui or not UIManager then return end
    _watching = true
    local scope = Timer.app_scope()
    local limit = tonumber(threshold_ms) or 300
    local last = nil
    local snap = nil
    local function snap_now()
        local p = M.paint or {}
        return { p.ui or 0, p.full or 0, p.partial or 0, p.flush or 0 }
    end
    local function tick()
        local t = now()
        local gap = last and (t - last) * 1000 or 0
        last = t
        if gap >= limit then
            local cur = snap_now()
            local busy = (phase_now() ~= "-")
            if snap then
                for i = 1, #cur do
                    if cur[i] ~= snap[i] then
                        busy = true
                        break
                    end
                end
            end
            if busy then
                emit("stall ms=%.0f mem_kb=%.0f %s phase=%s", gap, collectgarbage("count"),
                    paint_suffix(), phase_now())
            else
                emit("idle_gap ms=%.0f mem_kb=%.0f %s phase=-", gap, collectgarbage("count"),
                    paint_suffix())
            end
        end
        snap = snap_now()
        Timer.after("perf.paint_watch", 0.1, tick, scope)
    end
    Timer.after("perf.paint_watch", 0.1, tick, scope)
end
function M.phase(name)
    M.current = tostring(name)
    M.current_at = now()
end
local STALL_SLEEP_MS, STALL_LIMIT_MS = 10000, 200
local STALL_GAP_S, STALL_CAP, STALL_SUM_S = 3, 500, 60
local STALL_KEY = "perf.stall"
function M.stall_rule(gap_ms, over_ms, painted, opts)
    opts = opts or {}
    local sleep_ms = tonumber(opts.sleep_ms) or STALL_SLEEP_MS
    local limit = tonumber(opts.limit_ms) or STALL_LIMIT_MS
    gap_ms, over_ms = tonumber(gap_ms) or 0, tonumber(over_ms) or 0
    if gap_ms >= sleep_ms then return "sleep" end
    if over_ms < limit then return nil end
    if painted then return "paint" end
    return "stall"
end
M.stall = { n = 0, max_ms = 0, total_ms = 0 }
local _stall_on = false
function M.stall_watch(opts)
    if _stall_on then return false end
    if type(Timer.after) ~= "function" then return false end
    if not ((opts and opts.force == true) or os.getenv("XREAD_STALL_WATCH") == "1" or enabled()) then return false end
    local tick = tonumber(opts and opts.tick) or 1
    local limit = tonumber(opts and opts.limit_ms)
        or tonumber(os.getenv("XREAD_STALL_MS")) or STALL_LIMIT_MS
    local sleep_ms = tonumber(opts and opts.sleep_ms) or STALL_SLEEP_MS
    local cap = tonumber(opts and opts.cap) or STALL_CAP
    _stall_on = true
    installPaintCounter()
    local function paint_total()
        local p = M.paint
        return (p.ui or 0) + (p.full or 0) + (p.partial or 0) + (p.flush or 0)
    end
    local function say(fmt, ...)
        local ok_l, logger = Safe.probe(require, "logger")
        if not ok_l or not logger or type(logger.warn) ~= "function" then return end
        Safe.safe(logger.warn, "xread " .. string.format(fmt, ...))
    end
    local function note(fmt, ...)
        local ok_l, logger = Safe.probe(require, "logger")
        if not ok_l or not logger or type(logger.info) ~= "function" then return end
        Safe.safe(logger.info, "xread " .. string.format(fmt, ...))
    end
    note("stall_watch on tick=%.1fs limit=%.0fms sleep=%.0fs",
        tick, limit, sleep_ms / 1000)
    local last, last_write, sum_at, sum_n = nil, 0, nil, 0
    local seen = paint_total()
    local function record(over, gap)
        local s = M.stall
        s.n = s.n + 1
        s.total_ms = s.total_ms + over
        if over > s.max_ms then s.max_ms = over end
        local t = now()
        if s.n > cap or (t - last_write) < STALL_GAP_S then return end
        last_write = t
        local p = M.paint
        say("stall over=%.0fms gap=%.0fms phase=%s ui=%d full=%d mem_kb=%.0f",
            over, gap, phase_now(), p.ui or 0, p.full or 0,
            collectgarbage("count"))
    end
    local function summary(t)
        local s = M.stall
        if not sum_at then
            sum_at, sum_n = t, s.n
            return
        end
        if (t - sum_at) < STALL_SUM_S or s.n <= sum_n then return end
        sum_at, sum_n = t, s.n
        say("stall_summary n=%d max=%.0fms total=%.0fms", s.n, s.max_ms, s.total_ms)
    end
    local app_scope = Timer.app_scope()
    local function tick_fn()
        local t = now()
        if not last then last = t end
        local gap_ms = (t - last) * 1000
        last = t
        local seen_now = paint_total()
        local painted = seen_now ~= seen
        seen = seen_now
        local over = gap_ms - tick * 1000
        if M.stall_rule(gap_ms, over, painted,
                { sleep_ms = sleep_ms, limit_ms = limit }) == "stall" then
            record(over, gap_ms)
        end
        summary(t)
        Timer.after(STALL_KEY, tick, tick_fn, app_scope)
    end
    Timer.after(STALL_KEY, tick, tick_fn, app_scope)
    return true
end
function M.stall_summary()
    local s = M.stall
    return s.n, s.max_ms, s.total_ms
end
function M.mem_kb()
    return collectgarbage("count")
end
return M
