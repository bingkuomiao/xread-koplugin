-- scope 树承载 page/chapter/book/catalog/home/app；Timer/Poll/Subproc/AsyncHttp/nextTick
-- 未显式传 scope 时自动解析当前活动 scope，关闭/睡眠后撤销任务并丢弃迟到回调。
local M = {}
local seq, gen = 0, 0
local stats = { opened = 0, closed = 0, cleanups = 0, skipped = 0 }
local active = {}
M.suspended = false
function M.epoch() return gen end
function M.alive(scope)
    return type(scope) == "table" and scope.alive == true and scope.gen == gen
end
local function close_scope(scope, reason)
    if not scope or not scope.alive then return 0 end
    scope.alive, scope.reason = false, reason or "close"
    local n = 0
    for _, child in ipairs(scope.children) do
        if child.alive then n = n + close_scope(child, scope.reason) end
    end
    scope.children = {}
    for i = #scope._cleanups, 1, -1 do
        local e = scope._cleanups[i]
        if e and not e.done then
            e.done = true
            if type(e.fn) == "function" then
                n = n + 1
                stats.cleanups = stats.cleanups + 1
                e.fn(scope)
            end
        end
    end
    scope._cleanups = {}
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
local function pick_scope()
    local best
    for _, s in pairs(active) do
        if M.alive(s) and (not best or s.id > best.id) then best = s end
    end
    return best
end
function M.current_scope() return pick_scope() end
function M.resolve(scope)
    if type(scope) == "string" then scope = M.current(scope) end
    if scope ~= nil then return M.alive(scope) and scope or nil end
    return pick_scope()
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
function M.bind(scope, fn)
    if type(fn) ~= "function" then return fn end
    local explicit = scope ~= nil
    local s = M.resolve(scope)
    if not s then
        if explicit or M.suspended then
            return function() stats.skipped = stats.skipped + 1 end
        end
        return fn
    end
    return function(...)
        if not M.alive(s) then stats.skipped = stats.skipped + 1; return nil end
        return fn(...)
    end
end
function M.add_cleanup(scope, fn)
    scope = M.resolve(scope)
    if not M.alive(scope) or type(fn) ~= "function" then return nil end
    local entry = { done = false, fn = fn }
    scope._cleanups[#scope._cleanups + 1] = entry
    return entry
end
function M.next_tick(fn, scope)
    if type(fn) ~= "function" then return end
    local s = M.resolve(scope)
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
function M.suspend(reason)
    if M.suspended then return 0 end
    M.suspended = true
    gen = gen + 1
    return M.close_all(reason or "suspend")
end
function M.resume()
    M.suspended = false
    gen = gen + 1
    M.acquire("app", "app")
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
        cleanups = stats.cleanups, skipped = stats.skipped }
end
return M
