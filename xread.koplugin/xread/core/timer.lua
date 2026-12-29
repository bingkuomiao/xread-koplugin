-- xread/core/timer.lua — 统一 Timer 出口；必须显式传 scope，不再猜测当前 scope。
local UIManager = require("ui/uimanager")
local Err = require("xread.core.err")
local Safe = Err.scope("timer")
local M = {}
local LC
function M.set_lifecycle(lc) LC = lc end
local function resolve(scope, tag)
    if LC then return LC.require(scope, tag or "timer") end
    if scope and scope.alive then return scope end
    if scope == nil then return nil end
end
local tasks, entries, task_base = {}, {}, {}
local function schedule_in(delay, task) UIManager:scheduleIn(delay, task) end
local function drop_entry(entry)
    if not entry then return end
    entry.done = true
    if LC and type(LC.remove_cleanup) == "function" then LC.remove_cleanup(entry) end
    entry.fn = nil
end
function M.after(key, delay, fn, scope)
    local managed = LC ~= nil
    scope = resolve(scope, "timer.after")
    if managed and not scope then return end
    if scope and not scope.alive then return end
    if managed and type(fn) == "function" then fn = LC.bind(scope, fn) end
    local base_key = tostring(key)
    key = base_key
    if scope then key = tostring(scope.prefix or "") .. base_key end
    M.cancel(key)
    local entry
    if scope then
        entry = { done = false, fn = function() M.cancel(key) end, scope = scope }
        scope._cleanups = scope._cleanups or {}
        scope._cleanups[#scope._cleanups + 1] = entry
        entries[key] = entry
    end
    local task
    task = function()
        if tasks[key] ~= task then return end
        tasks[key] = nil
        task_base[key] = nil
        entries[key] = nil
        drop_entry(entry)
        if scope and not scope.alive then return end
        Err.safe("timer", "task:" .. tostring(key), nil, fn)
    end
    tasks[key] = task
    task_base[key] = base_key
    schedule_in(delay, task)
    return key
end
local fire_seq = 0
--- @return string key 需要提前撤销时传给 M.cancel
--- 生命周期无关定时器：用于 UI 刷新合并/冻结 watchdog，不随页面 scope 关闭被撤销。
function M.after_global(key, delay, fn)
    key = tostring(key or "global"); M.cancel(key)
    if type(fn) ~= "function" then return key end
    local task; task = function()
        if tasks[key] ~= task then return end
        tasks[key] = nil; task_base[key] = nil; Err.safe("timer", "task:" .. tostring(key), nil, fn)
    end
    tasks[key] = task; task_base[key] = key; schedule_in(delay or 0, task)
    return key
end
function M.fire(prefix, delay, fn, scope)
    fire_seq = fire_seq + 1
    local key = tostring(prefix or "fire") .. "#" .. tostring(fire_seq)
    return M.after(key, delay, fn, scope)
end
function M.next_tick(fn, scope)
    if LC then return LC.next_tick(fn, scope) end
    return Err.next_tick(fn, scope)
end
function M.app_scope()
    return LC and LC.current("app") or nil
end
function M.book_scope()
    if not LC then return nil end
    return LC.current("book") or LC.app()
end
function M.home_scope()
    if not LC then return nil end
    return LC.current("home") or LC.app()
end
local next_obj_id = 0
function M.key_for(obj, tag)
    tag = tostring(tag or "t")
    if type(obj) ~= "table" then return tag end
    local ids = obj._xread_timer_ids
    if type(ids) ~= "table" then ids = {}; obj._xread_timer_ids = ids end
    local k = ids[tag]
    if not k then
        next_obj_id = next_obj_id + 1
        k = tag .. "#" .. tostring(next_obj_id)
        ids[tag] = k
    end
    return k
end
function M.cancel(key)
    key = tostring(key or "")
    local function cancel_one(k)
        local entry = entries[k]
        if entry then entries[k] = nil; drop_entry(entry) end
        task_base[k] = nil
        local task = tasks[k]
        if not task then return false end
        tasks[k] = nil
        Safe.safe(function() UIManager:unschedule(task) end)
        return true
    end
    if tasks[key] or entries[key] or task_base[key] then cancel_one(key) end
    -- 兼容历史调用 Timer.cancel("raw.key")：Timer.after 会把 key 加上 scope 前缀，
    -- 这里按 base key 反查并撤销同一逻辑 key，避免旧回调取消不掉直到 scope 关闭。
    local hit = {}
    for full, base in pairs(task_base) do
        if base == key and full ~= key then hit[#hit + 1] = full end
    end
    for i = 1, #hit do cancel_one(hit[i]) end
end
function M.cancel_prefix(prefix)
    prefix = tostring(prefix or "")
    local hit = {}
    for k in pairs(tasks) do
        if k:sub(1, #prefix) == prefix then hit[#hit + 1] = k end
    end
    for i = 1, #hit do M.cancel(hit[i]) end
    return #hit
end
function M.cancel_contains(fragment)
    fragment = tostring(fragment or "")
    local hit = {}
    for k in pairs(tasks) do
        if k:find(fragment, 1, true) then hit[#hit + 1] = k end
    end
    for i = 1, #hit do M.cancel(hit[i]) end
    return #hit
end
function M.live(key) return tasks[key] ~= nil end
--- os.clock() 是 CPU 时间，等待 I/O/绘图时几乎不走；ffiutil.gettime() 才是墙钟。
function M.now()
    local ffiutil = require("ffi/util")
    local ok, sec, usec = Safe.safe(function()
        local s, u = ffiutil.gettime()
        return s, u
    end)
    if ok and sec then
        return (tonumber(sec) or 0) + (tonumber(usec) or 0) / 1000000
    end
    return os.time()
end
return M
