-- xread/core/timer.lua
local UIManager = require("ui/uimanager")
local Err = require("xread.core.err")
local Safe = Err.scope("timer")
local M = {}
local tasks, entries = {}, {}
function M.after(key, delay, fn, scope)
    if scope and not scope.alive then return end
    key = tostring(key)
    if scope then key = tostring(scope.prefix or "") .. key end
    M.cancel(key)
    local entry
    if scope then
        entry = { done = false, fn = function() M.cancel(key) end }
        scope._cleanups = scope._cleanups or {}
        scope._cleanups[#scope._cleanups + 1] = entry
        entries[key] = entry
    end
    local task
    task = function()
        if tasks[key] ~= task then return end
        tasks[key] = nil
        if entry then entry.done = true; entries[key] = nil end
        if scope and not scope.alive then return end
        Err.safe("timer", "task:" .. tostring(key), nil, fn)
    end
    tasks[key] = task
    UIManager:scheduleIn(delay, task)
end
local fire_seq = 0
--- @return string key 需要提前撤销时传给 M.cancel
function M.fire(prefix, delay, fn, scope)
    fire_seq = fire_seq + 1
    local key = tostring(prefix or "fire") .. "#" .. tostring(fire_seq)
    M.after(key, delay, fn, scope)
    if scope then key = tostring(scope.prefix or "") .. key end
    return key
end
local next_obj_id = 0
function M.key_for(obj, tag)
    tag = tostring(tag or "t")
    if type(obj) ~= "table" then return tag end
    local ids = obj._xread_timer_ids
    if type(ids) ~= "table" then
        ids = {}
        obj._xread_timer_ids = ids
    end
    local k = ids[tag]
    if not k then
        next_obj_id = next_obj_id + 1
        k = tag .. "#" .. tostring(next_obj_id)
        ids[tag] = k
    end
    return k
end
function M.cancel(key)
    local task = tasks[key]
    if entries[key] then entries[key].done = true; entries[key] = nil end
    if not task then return end
    tasks[key] = nil
    Safe.safe(function() UIManager:unschedule(task) end)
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
function M.live(key)
    return tasks[key] ~= nil
end
--- 0.8.13：wall_clock 合并进统一计时模块，去掉 9 处重复 require 边。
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
