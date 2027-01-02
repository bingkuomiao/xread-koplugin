--
-- 目标：每一次“吞掉”的异常都留一个 E<模块><序号>，日志里能 grep 到，
-- 用户报障时报这个号就能定位到具体一行 + traceback，而不是只有一个“操作失败”。
--
-- 用法：
--   local Err = require("xread.core.err")
--   local ok, v = Err.safe("net", "shelf.fetch", { url = url }, function() ... end)
--   local fn = Err.wrap("ui", "panel.build", nil, function(a, b) ... end)
--
-- 约束：
--   * 不改业务返回值语义：成功时原样透传所有返回值；失败时返回 nil, err_id。
--   * 只在日志里加一行 [ERR]（warn 级），不弹窗、不改变控制流。
--   * err_id 只在进程内自增，重启从 1 开始；跨会话靠 trace_id + 时间戳关联。
local logger = require("logger")
local function _(s)
    local ok, g = pcall(require, "gettext")
    return (ok and type(g) == "function") and g(s) or s
end
local Trace = require("xread.core.trace")
local Err = {}
-- 模块前缀：E<字母><4 位序号>，一眼看出是哪个域
local PREFIX = {
    main = "M", net = "N", cache = "C", ui = "U",
    comic = "K", data = "D", sync = "S", misc = "X",
}
local seq = 0
--- [ERR] 是排查第一现场，不能因为「日志级别＝关闭」就从可导出日志里消失——
--- 用户点「导出」拿到的包里连一条错误都没有，等于没法报障。
Err.file_sink = nil
--- 同一处错误反复失败（预取/轮询）时只打一次 traceback，其余折叠成计数，
--- 否则 20~30 行 traceback 每轮刷一遍，控制台和日志文件都被淹没。
--- 「网络错误 nil」与「网络错误 timeout」交替出现时会互相顶掉，两边都不折叠 ——
--- 真机一份日志里同一轮失败刷了 6 条 [ERR] + 60 行栈。
local dup_seen = {}
local DUP_MAX = 32          -- 表上限：异常种类再多也不会无限涨
local DUP_WINDOW = 20       -- 同一条错误 20s 内只打一次完整现场
local function dup_count_of(sig, now)
    local rec = dup_seen[sig]
    if rec and (now - rec.at) <= DUP_WINDOW then
        rec.n = rec.n + 1
        return rec.n
    end
    local n = 0
    for _ in pairs(dup_seen) do n = n + 1 end
    if n >= DUP_MAX then dup_seen = {} end
    dup_seen[sig] = { at = now, n = 0 }
    return nil
end
--- 网络类失败（连不上/超时/被拒）的栈每次都一样，没有任何信息量：
--- 只留一行现场，别让 20 行 traceback 把日志冲掉（真机 12k 行里几百行是这个）。
local function is_net_failure(text)
    local s = tostring(text or "")
    return s:find("网络错误", 1, true) ~= nil
        or s:match("HTTP %u+ 失败") ~= nil
        or s:find("超时", 1, true) ~= nil
        or s:find("连接被拒", 1, true) ~= nil
        -- 「主机不可达」之前没命中，每次探活都刷十几行 traceback，把真错误淹没）。
        or s:find("主机不可达", 1, true) ~= nil
        or s:find("无法解析主机名", 1, true) ~= nil
        or s:find("端口不通", 1, true) ~= nil
end
function Err.newId(mod)
    seq = seq + 1
    local p = PREFIX[tostring(mod or "misc")] or "X"
    return string.format("E%s%04d", p, seq % 10000)
end
local function ctxText(ctx)
    if type(ctx) ~= "table" then return tostring(ctx or "") end
    local parts = {}
    for k, v in pairs(ctx) do
        local ok, s = pcall(tostring, v)
        parts[#parts + 1] = tostring(k) .. "=" .. (ok and s or "?")
    end
    table.sort(parts)
    return table.concat(parts, " ")
end
local function traceId()
    local ok, s = pcall(function()
        return tostring(SHARED and Trace.open_trace or "-")
    end)
    return ok and s or "-"
end
--- 失败出口：写一行结构化错误日志。
function Err.report(mod, op, id, ctx, err)
    local err_text = tostring(err)
    local tb = debug and debug.traceback and debug.traceback(err_text, 2) or err_text
    local line = string.format("[ERR] id=%s mod=%s op=%s trace=%s %s err=%s",
        id, tostring(mod), tostring(op), traceId(), ctxText(ctx), err_text)
    pcall(function() logger.warn("xread " .. line) end)
    if type(Err.file_sink) == "function" then
        pcall(Err.file_sink, line)
    end
    -- 同一 mod+op+错误文本 20s 内重复：只记一行折叠提示，不再打 traceback。
    -- 折叠提示用 [ERRDUP] 而非 [ERR]：它不是新错误，不能让致命错误检测/日志统计把它算成一条新的 E 号。
    -- 签名使用完整错误文本：不能按字节截断，否则共享前缀的不同错误会被误折叠吞掉。
    local sig = tostring(mod) .. "|" .. tostring(op) .. "|" .. err_text
    local now = os.time()
    local hits = dup_count_of(sig, now)
    if hits then
        local note = string.format("%s 同一错误重复（累计 %d 次），traceback 省略", id, hits + 1)
        pcall(function() logger.warn("xread [ERRDUP] " .. note) end)
        if type(Err.file_sink) == "function" then pcall(Err.file_sink, "[ERRDUP] " .. note) end
        return id
    end
    if is_net_failure(err) then return id end
    -- traceback 单独一行，避免把首行撑爆（真机日志窗口很窄）
    pcall(function()
        local tb10 = tostring(tb):match("^[^\n]*(\n[^\n]*){0,9}") or tostring(tb)
        for l in (tb10 .. "\n…（栈后段省略）"):gmatch("[^\n]+") do
            logger.warn("xread [ERR] " .. id .. " " .. l)
            if type(Err.file_sink) == "function" then
                pcall(Err.file_sink, "[ERR] " .. id .. " " .. l)
            end
        end
    end)
    return id
end
--- safe(mod, op, ctx, fn, ...)：pcall 的可回查版本。
--- @return true, ...（成功） | false, err_id, 原始文本（失败）
--- 注意：第三个返回值是给人看的原文。要把失败原因弹给用户时用它，
function Err.safe(mod, op, ctx, fn, ...)
    if type(fn) ~= "function" then
        local id = Err.newId(mod)
        Err.report(mod, op, id, ctx, "not a function")
        return false, id, "not a function"
    end
    local n = select("#", ...)
    local args = { ... }
    local res = { pcall(fn, unpack(args, 1, n)) }
    if res[1] then
        return true, unpack(res, 2, #res)
    end
    -- 不再补一条 traceback——否则一次故障在真机日志里会出现两遍、三遍。
    local text = tostring(res[2])
    if type(res[2]) == "string" and res[2]:match("^E[A-Z]%d%d%d%d$") then
        return false, res[2], text
    end
    local id = Err.newId(mod)
    Err.report(mod, op, id, ctx, res[2])
    return false, id, text
end
--- safe_text(mod, op, ctx, fn, ...)：同 Err.safe，但失败时把「原始错误文本」一并交回。
--- err_id 只用于日志和用户报障，绝不能当消息抛到界面上。
--- @return true, ...（成功） | false, 原始文本, err_id（失败）
function Err.safe_text(mod, op, ctx, fn, ...)
    if type(fn) ~= "function" then
        local id = Err.newId(mod)
        Err.report(mod, op, id, ctx, "not a function")
        return false, "not a function", id
    end
    local n = select("#", ...)
    local args = { ... }
    local res = { pcall(fn, unpack(args, 1, n)) }
    if res[1] then return true, unpack(res, 2, #res) end
    local text = tostring(res[2])
    -- 内层已是 E 号（原文已在那一层进过日志）：只能把号当文本，避免再刷一遍
    if text:match("^E[A-Z]%d%d%d%d$") then return false, text, text end
    local id = Err.newId(mod)
    Err.report(mod, op, id, ctx, res[2])
    return false, text, id
end
--- probe(mod, op, fn, ...)：静默 pcall。
--- 只给“预期可能失败且失败属正常”的探测调用用：可选 require（socket/archiver）、
--- loadfile 语法探测、rmdir 回退、unschedule 未排队的定时器。这些不是错误，
--- 走 Err.safe 会把 [ERR]+traceback 刷满日志，所以单独留一个不写日志的出口。
function Err.probe(mod, op, fn, ...)
    if type(fn) ~= "function" then return false, "not a function" end
    return pcall(fn, ...)
end
--- 生命周期感知的下一拍调度：页面关闭/睡眠后迟到回调静默丢弃。
function Err.next_tick(fn, scope)
    if type(fn) ~= "function" then return end
    local LC = package.loaded["xread.core.lifecycle"]
    if LC then return LC.next_tick(fn, scope) end
    local UIManager = package.loaded["ui/uimanager"] or require("ui/uimanager")
    UIManager:nextTick(fn)
end

function Err.app_scope() local LC = package.loaded["xread.core.lifecycle"]; return LC and LC.app() or nil end
--- scope(tag, op)：把模块前缀绑死，返回 { safe = ..., text = ..., probe = ... }。
--- 统一用 scope 绑定，每个文件只多一行：
---   local Safe = require("xread.core.err").scope("cache")
---   Safe.safe(fn, ...)   -- 记 [ERR]
---   Safe.probe(fn, ...)  -- 静默（预期可能失败）
---
--- 是纯样板（19 处一字不差），改为 `local guard = Err.scope(m, op).safe`。
--- op 允许显式给出：历史上有几处 op 与 tag 不同名（comic_plate.op、quick.guard、
--- host.catalog.guard），收口时把原值原样传进来，日志里的 mod/op 与用户报障
--- 拿到的 E 号前缀都保持不变——纯搬运不该让任何一条旧日志的 grep 失效。
function Err.scope(tag, op)
    local m = tostring(tag or "misc")
    local o = tostring(op or (m .. ".guard"))
    local S = {}
    function S.safe(fn, ...) return Err.safe(m, o, nil, fn, ...) end
    function S.text(fn, ...) return Err.safe_text(m, o, nil, fn, ...) end
    function S.probe(fn, ...) return Err.probe(m, m .. ".probe", fn, ...) end
    function S.next_tick(fn, scope) return Err.next_tick(fn, scope) end; function S.app_scope() return Err.app_scope() end
    return S
end
--- wrap(mod, op, ctx, fn)：返回一个同签名函数，异常不再向上抛。
function Err.wrap(mod, op, ctx, fn)
    return function(...)
        return Err.safe(mod, op, ctx, fn, ...)
    end
end
local function utf8_prefix(s, max_bytes)
    if #s <= max_bytes then return s end
    local cut = max_bytes
    while cut > 0 do
        local b = s:byte(cut + 1)
        if not b or b < 0x80 or b > 0xBF then break end
        cut = cut - 1
    end
    return s:sub(1, cut)
end

--- 把底层异常文本清洗成用户可读的中文提示，并保留 `head + 括号提示` 的分段形式。
function Err.readable_error(msg)
    local s = tostring(msg or "")
    s = s:gsub("[%w_%-%./]+%.lua:%d+:%s*", "")
    s = s:gsub("https?://%S+", _("（服务器地址）"))
    s = s:gsub("/[%w%.%-%_]+(:/?[%w%.%-%_]+)+/?", _("（本机文件）"))
    s = s:gsub("%s+", " ")
    local low = s:lower()
    if low:find("endpoint is not connected", 1, true)
            or low:find("connection refused", 1, true)
            or low:find("connect failed", 1, true) then
        return _("无法连接服务器（地址或端口不通）")
    elseif low:find("timed out", 1, true) or low:find("timeout", 1, true) then
        return _("连接超时（服务器无响应）")
    elseif low:find("name or service not known", 1, true)
            or low:find("host not found", 1, true) then
        return _("服务器地址无法解析")
    elseif low:find("network is unreachable", 1, true) then
        return _("网络不可达（检查 Wi-Fi）")
    end
    if #s > 90 then s = utf8_prefix(s, 90) .. "…" end
    return s
end

function Err.readable_error_parts(msg)
    local s = Err.readable_error(msg)
    local ob = s:find("（", 1, true)
    if ob and s:match("）$") then
        local cb = s:find("）", ob, true)
        if cb and cb > ob then
            return s:sub(1, ob - 1), s:sub(ob, cb + 2)
        end
    end
    return s, nil
end

return Err
