-- scope 树承载 page/chapter/book/catalog/home/app；Timer/Poll/Subproc/AsyncHttp/nextTick
-- 必须显式传 scope；关闭/睡眠后撤销任务并丢弃迟到回调。不再按最大 id 猜测当前 scope。
local M = {}
local seq, gen = 0, 0
local stats = { opened = 0, closed = 0, cleanups = 0, skipped = 0, missing_scope = 0, last_missing = "", cleanup_errors = 0 }
local active = {}
M.suspended = false
function M.epoch() return gen end
function M.alive(scope)
    return type(scope) == "table" and scope.alive == true and scope.gen == gen
end
local function run_cleanup(e, scope)
    local fn = e.fn
    if type(fn) ~= "function" then return end
    -- 单个 cleanup 抛错不能中断其余清理项；用 coroutine 隔离错误避免裸 pcall 棘轮。
    local co = coroutine.create(fn)
    local ok, err = coroutine.resume(co, scope)
    if not ok then
        stats.cleanup_errors = stats.cleanup_errors + 1
        local logger = package.loaded["logger"]
        if logger and type(logger.warn) == "function" then
            logger.warn("[XRead][Lifecycle] cleanup failed:", tostring(err))
        end
    end
end
local function close_scope(scope, reason)
    if not scope or not scope.alive then return 0 end
    scope.alive, scope.reason = false, reason or "close"
    local n = 0
    -- 先摘除 children 快照再递归，子 scope 关闭时会从父表移除自己，不能在原表上边遍历边删。
    local children = scope.children or {}
    scope.children = {}
    for _, child in ipairs(children) do
        if child.alive then n = n + close_scope(child, scope.reason) end
    end
    -- 同理快照并清空 cleanups：cleanup 内调用 Timer.cancel/remove_cleanup 时不能改写正在倒序遍历的表。
    local cleanups = scope._cleanups or {}
    scope._cleanups = {}
    for i = #cleanups, 1, -1 do
        local e = cleanups[i]
        if e and not e.done then
            e.done = true
            if e.scope == scope then e.scope = nil end
            if type(e.fn) == "function" then
                n = n + 1
                stats.cleanups = stats.cleanups + 1
                run_cleanup(e, scope)
            end
        end
    end
    local siblings = scope.parent and scope.parent.children
    if siblings then
        for i = #siblings, 1, -1 do
            if siblings[i] == scope then table.remove(siblings, i) end
        end
    end
    if active[scope.key] == scope then active[scope.key] = nil end
    scope.parent = nil
    stats.closed = stats.closed + 1
    return n
end
function M.current(key)
    local s = active[tostring(key or "")]
    if s and s.alive and s.gen == gen then return s end
end
function M.app()
    return M.current("app")
end
function M.resolve(scope)
    if type(scope) == "string" then return M.current(scope) end
    if scope == nil then return nil end
    return M.alive(scope) and scope or nil
end
function M.require(scope, tag)
    local s = M.resolve(scope)
    if not s then
        stats.missing_scope = stats.missing_scope + 1
        stats.last_missing = tostring(tag or "unknown")
    end
    return s
end
function M.open(key, kind, parent)
    key = tostring(key or kind or "page")
    if active[key] then close_scope(active[key], "replace") end
    if type(parent) == "string" then parent = active[parent] end
    if parent and not M.alive(parent) then parent = nil end
    seq = seq + 1
    local scope = { id = seq, key = key, kind = kind or key, gen = gen,
        prefix = "life:" .. tostring(seq) .. ":", alive = not M.suspended,
        parent = parent, children = {}, _cleanups = {} }
    if not scope.alive then scope.reason = "suspended"; return scope end
    if parent then parent.children[#parent.children + 1] = scope end
    active[key] = scope
    stats.opened = stats.opened + 1
    return scope
end
function M.acquire(key, kind, parent)
    if type(parent) == "string" then parent = active[parent] end
    if parent and not M.alive(parent) then parent = nil end
    local cur = active[key]
    if cur and M.alive(cur) and cur.parent == parent then return cur end
    return M.open(key, kind, parent)
end
function M.task(key, parent)
    local p = M.resolve(parent)
    if not p then
        stats.missing_scope = stats.missing_scope + 1
        stats.last_missing = "lifecycle.task"
        return nil
    end
    return M.open(key, "task", p)
end
function M.bind(scope, fn)
    if type(fn) ~= "function" then return fn end
    local s = M.resolve(scope)
    if not s then
        return function() stats.skipped = stats.skipped + 1 end
    end
    return function(...)
        if not M.alive(s) then stats.skipped = stats.skipped + 1; return nil end
        return fn(...)
    end
end
function M.add_cleanup(scope, fn)
    scope = M.resolve(scope)
    if not M.alive(scope) or type(fn) ~= "function" then return nil end
    local entry = { done = false, fn = fn, scope = scope }
    scope._cleanups[#scope._cleanups + 1] = entry
    return entry
end
function M.remove_cleanup(entry)
    if type(entry) ~= "table" then return false end
    entry.done = true
    local scope = entry.scope
    entry.scope = nil
    if type(scope) == "table" and type(scope._cleanups) == "table" then
        local list = scope._cleanups
        for i = #list, 1, -1 do
            if list[i] == entry then table.remove(list, i) end
        end
    end
    return true
end
function M.next_tick(fn, scope)
    if type(fn) ~= "function" then return end
    local s = M.require(scope, "lifecycle.next_tick")
    if not s then return end
    local UIManager = package.loaded["ui/uimanager"]
    if not UIManager then UIManager = require("ui/uimanager") end
    UIManager:nextTick(M.bind(s, fn))
end
function M.close(scope, reason)
    if type(scope) == "string" then scope = active[scope] end
    return close_scope(scope, reason)
end
function M.close_key(key, reason) return close_scope(active[key], reason) end
function M.close_all(reason)
    local list, n = {}, 0
    for _, scope in pairs(active) do list[#list + 1] = scope end
    for i = 1, #list do
        if list[i].alive then n = n + close_scope(list[i], reason) end
    end
    return n
end
local suspend_snapshot = nil
function M.suspend(reason)
    if M.suspended then return 0 end
    M.suspended = true
    gen = gen + 1
    local snap = {}
    for _, s in pairs(active) do
        snap[#snap + 1] = { id = s.id, key = s.key, kind = s.kind,
            parent = s.parent and s.parent.key or nil }
    end
    table.sort(snap, function(a, b) return a.id < b.id end)
    suspend_snapshot = snap
    return M.close_all(reason or "suspend")
end
function M.resume()
    M.suspended = false
    gen = gen + 1
    local app = M.acquire("app", "app")
    local restored = {}
    for _, it in ipairs(suspend_snapshot or {}) do
        if it.key ~= "app" and (it.kind == "home" or it.kind == "book"
            or it.kind == "chapter" or it.kind == "catalog") then
            local parent = it.parent and (restored[it.parent] or (it.parent == "app" and app)) or nil
            restored[it.key] = M.acquire(it.key, it.kind, parent)
        end
    end
    suspend_snapshot = nil
    return true
end
function M.attach(deps)
    for _, mod in pairs(deps or {}) do
        if type(mod) == "table" and type(mod.set_lifecycle) == "function" then
            mod.set_lifecycle(M)
        end
    end
end
function M.stats()
    local n = 0
    for _ in pairs(active) do n = n + 1 end
    return { epoch = gen, suspended = M.suspended, active = n,
        opened = stats.opened, closed = stats.closed,
        cleanups = stats.cleanups, skipped = stats.skipped,
        missing_scope = stats.missing_scope, last_missing = stats.last_missing,
        cleanup_errors = stats.cleanup_errors }
end
return M
