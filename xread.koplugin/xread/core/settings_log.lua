--
-- 两块耦合很紧：saveSetting 要把 log_level 同步给日志分流器，
-- 所以放在同一模块里，log_tap 不再是 main.lua 的局部状态。
local logger = require("logger")
local util = require("util")
local WallClock = require("xread.core.timer")
local Paths = require("xread.core.paths")
local Plog = require("xread.core.plog")
local Err = require("xread.core.err")
local Trace = require("xread.core.trace")
local guard = Err.scope("settings", "settings.guard").safe
local function probe(fn, ...) return Err.probe("settings", "settings.probe", fn, ...) end
local wallClock = WallClock.now
local M, api = {}, {}
function M.setup(env)
    local XRead = env.XRead
    local SHARED = env.SHARED
    local BOOK_DIR = Paths.bookDir()
    local DIAG_DIR = Paths.diagDir()
-- ---------- 设置读写 ----------
-- 日志分流器状态（定义提前到这里：saveSetting 要把新级别同步给它，见下）
local log_tap = {}
function api.getSetting(self, key, default)
    local v = self.settings:readSetting(key)
    if v == nil or v == "" then return default end
    return v
end
function api.saveSetting(self, key, value)
    local old = nil
    guard(function() old = self.settings:readSetting(key) end)
    -- 0.7.48：值没变就不写盘/flush/记日志（诊断中地址页退出曾连续 4 次同值落盘）。
    if old == value then return end
    self.settings:saveSetting(key, value)
    self.settings:flush()
    -- 日志级别的读方是分流器共用的那一份 settings（FM / ReaderUI 各有一个实例，
    -- 各持一份 data）。改完顺手同步过去，否则另一个实例仍然按旧值决定写不写。
    if key == "log_level" then
        local shared = log_tap.settings
        if shared and shared ~= self.settings and shared.data then
            shared.data[key] = value
        end
    end
    -- 之前只记业务动作，缓存管理里点额度、预加载章节、目录有效期这些
    -- 纯配置项在 xread_debug.log 里查不到任何痕迹。密码类键不回显明文。
    guard(function()
        if key == "log_level" then
            -- 这一项决定「写不写日志」，先按新级别同步再记，否则调到「警告」后
            -- 这条自身也会被过滤掉，看不到「改成了什么」。
            local shared = log_tap.settings
            if shared and shared.data then shared.data[key] = value end
        end
        local SECRET_KEYS = { password = true, passwd = true, token = true, auth = true,
            pinlock_hash = true, pinlock_salt = true, address = true, username = true,
            secureKey = true, userNS = true, backendAddress = true, diag_upload_auth = true }
        local low_key = tostring(key or ""):lower()
        local is_secret = SECRET_KEYS[key] == true
            or low_key:find("token", 1, true) ~= nil
            or low_key:find("password", 1, true) ~= nil
            or low_key:find("auth", 1, true) ~= nil
            or low_key:find("securekey", 1, true) ~= nil
            or low_key:find("pinlock_hash", 1, true) ~= nil
            or low_key:find("pinlock_salt", 1, true) ~= nil
        local new_s = tostring(value)
        local old_s = tostring(old)
        if is_secret then
            new_s = new_s ~= "" and "***" or ""
            old_s = old_s ~= "" and "***" or ""
        end
        logger.info("xread setting key=" .. tostring(key)
            .. " old=" .. old_s .. " new=" .. new_s)
    end)
end
-- 0.7.82：书架整页布局，4x4（默认，每页 16 本）/ 3x3（每页 9 本）。
function api.shelfLayoutMode(self)
    local v = tostring(api.getSetting(self, "shelf_layout", "4x4") or "4x4")
    if v == "3x3" then return "3x3" end
    return "4x4"
end
-- 「测试管理 → 前端日志级别」与全局 logger 分流器：按级别把插件日志追加到 xread_debug.log。
local LOG_LEVEL_RANK = { debug = 3, normal = 2, warn = 1 }
-- 只接管本插件自己的输出，KOReader 与其它插件的日志一条都不碰
local LOG_TAP_PREFIX = { "xread", "[XRead]", "[XRead]" }
-- 0.8.26：日志服务挂 SHARED.services.settings_log，不再占用 XRead 方法位。
-- 返回释放的字节数；只删文件、不立刻重建，避免「清了又写一行」看起来没清干净。
function api.clearDebugLog()
    local freed = 0
    local paths = { Paths.debugLogPath(), Paths.debugLogPath() .. ".1" }
    for _i = 1, #paths do
        local p = paths[_i]
        local f = io.open(p, "r")
        if f then
            local s = f:seek("end")
            f:close()
            freed = freed + (tonumber(s) or 0)
        end
        os.remove(p)
    end
    -- 清完先静音，直到下次启动 initLogTap 自动恢复。
    log_tap.mute = true
    -- 控制台留痕即可，不写回文件
    local raw = log_tap.raw and log_tap.raw.info
    if type(raw) == "function" then
        guard(raw, "xread diag", string.format("clear_log freed=%d", freed))
    end
    return freed
end
local function log_level_of(settings)
    if not settings then return nil end
    local ok, lv = guard(function()
        local v = tostring(settings:readSetting("log_level") or "")
        if LOG_LEVEL_RANK[v] then return v end
        return nil
    end)
    if ok then return lv end
    return nil
end
function api.debugLogLevel()
    return log_level_of(log_tap.settings or (SHARED.runtime:get("plugin") and SHARED.runtime:get("plugin").settings))
end
local LOG_MAX_BYTES = 2 * 1024 * 1024
local LOG_CHECK_EVERY = 256 * 1024
local function rotate_log_if_needed()
    local path = log_tap.path
    if not path then return false end
    local f = io.open(path, "r")
    if not f then return false end
    local size = f:seek("end")
    f:close()
    if size and size > LOG_MAX_BYTES then
        os.remove(path .. ".1"); os.rename(path, path .. ".1"); return true
    end
    return false
end
local function log_version_header(reason)
    if not log_tap.path or log_tap.mute then return end
    local f = io.open(log_tap.path, "a"); if not f then return end
    local ver = tostring(log_tap.runtime_version or "?")
    guard(function() f:write(string.format("%s === log file start version=%s runtime_version=%s reason=%s data=%s\n", os.date("[%m-%d %H:%M:%S]"), ver, ver, tostring(reason or "rotate"), tostring(BOOK_DIR))) end)
    f:close()
end
local function log_append(text, body)
    local path = log_tap.path
    if not path or log_tap.mute then return end
    local f = io.open(path, "a")
    if not f then return end
    guard(function()
        f:write(text, "\n")
    end)
    f:close()
    log_tap.written = (log_tap.written or 0) + #text + 1
    if log_tap.written >= LOG_CHECK_EVERY then
        log_tap.written = 0
        local rotated = false
        guard(function() rotated = rotate_log_if_needed() end)
        if rotated then log_tap.last_write = nil; log_version_header("rotate") end
    end
    -- 0.7.13：记住刚写进去的正文（不带时间戳/级别前缀），给 [ERR] sink 去重用
    log_tap.last_write = { body = tostring(body or text), at = os.time() }
end
-- 把 logger.info("xread ...", a, b) 拼成一行（logger 自己也是空格拼接）
local function log_join(first, ...)
    local n = select("#", ...)
    if n == 0 then return tostring(first) end
    local parts = { tostring(first) }
    for _i = 1, n do
        local v = select(_i, ...)
        local ok, s = guard(tostring, v)
        parts[#parts + 1] = ok and s or "?"
    end
    return table.concat(parts, " ")
end
-- 包一层：命中前缀 → 先落盘（按级别过滤），再原样交给原函数打控制台
local function log_tap_make(kind, rank, orig)
    if type(orig) ~= "function" then return orig end
    return function(first, ...)
        if type(first) == "string" then
            for _i = 1, #LOG_TAP_PREFIX do
                local p = LOG_TAP_PREFIX[_i]
                if first:sub(1, #p) == p then
                    local body = log_join(first, ...)
                    guard(function()
                        local cur = log_level_of(log_tap.settings)
                        if not cur then return end
                        if (LOG_LEVEL_RANK[cur] or 0) < rank then return end
                        log_append(string.format("%s [%s] %s",
                            os.date("[%m-%d %H:%M:%S]"), kind, body), body)
                    end)
                    break
                end
            end
        end
        return orig(first, ...)
    end
end
-- 读取上一会话版本：runtime_version.txt 优先；首次升级或文件丢失时回退扫日志。
local function last_logged_version(path)
    local f = path and io.open(path, "r"); if not f then return nil end
    local s = f:read("*a") or ""; f:close()
    local last = nil
    for v in s:gmatch("session start version=([^%s]+)") do last = v end
    return last
end
-- 在 init 里调一次。装了之后插件所有 logger.* 都会进诊断日志文件。
function api.initLogTap(plugin)
    log_tap.settings = plugin.settings
    log_tap.path = Paths.debugLogPath()
    log_tap.mute = false -- 清除置于本轮静音，重启恢复
    if log_tap.installed then return end
    log_tap.installed = true
    guard(function() util.makePath(BOOK_DIR) end)
    guard(function() util.makePath(DIAG_DIR) end)
    guard(function()
        local ok_d, D = probe(require, "xread.core.diag")
        if ok_d and D and D.cleanup then D.cleanup() end
    end)
    -- 用户只把 xread_debug.log 发过来，也能确认是哪一版、日志是否完整。
    local ver = "?"
    guard(function()
        local ok_m, meta = probe(dofile, tostring(plugin.path) .. "/_meta.lua")
        if ok_m and type(meta) == "table" and meta.version then ver = tostring(meta.version) end
    end)
    log_tap.runtime_version = ver; log_tap.written = 0
    -- 先轮转旧日志再写版本头，避免刚写的 session start 被轮转进 .1。
    guard(rotate_log_if_needed)
    guard(function()
        local vpath = DIAG_DIR .. "/runtime_version.txt"; local prev = nil
        local vf = io.open(vpath, "r")
        if vf then prev = (vf:read("*l") or ""):gsub("%s+$", ""); vf:close(); if prev == "" then prev = nil end end
        if not prev then prev = last_logged_version(log_tap.path) or last_logged_version(log_tap.path .. ".1") end
        log_append(string.format("%s === session start version=%s runtime_version=%s data=%s", os.date("[%m-%d %H:%M:%S]"), ver, ver, tostring(BOOK_DIR)))
        if prev and prev ~= "?" and prev ~= ver then log_append(string.format("%s === runtime switched %s -> %s", os.date("[%m-%d %H:%M:%S]"), prev, ver)) end
        local vt = vpath .. ".tmp"
        local wf = io.open(vt, "w")
        local okw = wf and wf:write(ver .. "\n")
        local okc = wf and wf:close()
        if not (okw and okc and os.rename(vt, vpath)) then guard(os.remove, vt) end
        log_append("=== 开关：设置→测试管理→前端日志级别。调试=全流程；正常=里程碑+警告；警告=仅失败")
        log_append("=== 页脚排查：grep footer_title / footer_page / footer_refresh / page_turn / footer_gate")
    end)
    log_tap.raw = {
        info = logger.info, warn = logger.warn, err = logger.err, dbg = logger.dbg,
    }
    local function apply()
        local raw = log_tap.raw or {}
        logger.info = log_tap_make("info", 2, raw.info)
        logger.warn = log_tap_make("warn", 1, raw.warn)
        logger.err  = log_tap_make("err",  1, raw.err)
        logger.dbg  = log_tap_make("dbg",  3, raw.dbg)
        logger.xreadLogBoundary = api.logBoundary
        logger.xreadRuntimeVersion = api.runtimeVersion
    end
    log_tap.apply = apply
    apply()
    Err.file_sink = function(line)
        if log_tap.mute or not log_tap.path then return end
        local body = tostring(line)
        local last = log_tap.last_write
        if last and (os.time() - (last.at or 0)) <= 2
            and tostring(last.body or ""):find(body, 1, true) then
            return
        end
        log_append(string.format("%s %s", os.date("[%m-%d %H:%M:%S]"), body), body)
    end
    guard(function()
        local ok_a, A = probe(require, "xread.core.autotest")
        if ok_a and A then
            A.sink = function(text)
                if not log_tap.path then return end
                local cur = log_level_of(log_tap.settings)
                if not cur then return end
                if (LOG_LEVEL_RANK[cur] or 0) < LOG_LEVEL_RANK.debug then return end
                log_append(string.format("%s [flow] %s", os.date("[%m-%d %H:%M:%S]"),
                    tostring(text)))
            end
        end
    end)
    -- Logger:setLevel 会把四个函数整体换成 noop / 原函数（换掉分流器）。
    -- 先摘再设再套，既保住分流器，也不破坏 KOReader 自己的级别语义。
    local orig_set_level = logger.setLevel
    if type(orig_set_level) == "function" and not logger._xread_setlevel_hooked then
        logger._xread_setlevel_hooked = true
        logger.setLevel = function(lg, lvl)
            local raw = log_tap.raw or {}
            logger.info, logger.warn = raw.info, raw.warn
            logger.err, logger.dbg = raw.err, raw.dbg
            local r = orig_set_level(lg, lvl)
            -- setLevel 之后才是「当前级别的真函数」，重新抓一份再套分流器
            log_tap.raw = {
                info = logger.info, warn = logger.warn, err = logger.err, dbg = logger.dbg,
            }
            if log_tap.apply then log_tap.apply() end
            return r
        end
    end
end
function api.runtimeVersion() return tostring(log_tap.runtime_version or "?") end
function api.logBoundary(text)
    if log_tap.path and not log_tap.mute then log_append(string.format("%s === %s", os.date("[%m-%d %H:%M:%S]"), tostring(text))) end
end
-- 内部出口：need 是这条日志的最低级别
function api.logWrite(need, tag, fmt, ...)
    local cur = api.debugLogLevel()
    if not cur then return end
    if (LOG_LEVEL_RANK[cur] or 0) < (LOG_LEVEL_RANK[need] or 2) then return end
    local ok, line = guard(string.format, fmt, ...)
    if not ok then line = tostring(fmt) end
    local text = string.format("%s [%s] %s", os.date("[%m-%d %H:%M:%S]"), tostring(tag), line)
    -- 控制台：用分流器之前的原始出口，否则这一行会被再写一遍文件
    local raw_out = log_tap.raw and log_tap.raw.info
    if type(raw_out) == "function" then guard(raw_out, "xread diag", text) end
    log_append(text)
end
-- 目标：一条 `trace=<id> op=<op> book=<slug> chap=<n> k=v` 的行就能把
-- open.request → open.written → open.show / sync.submit 串起来，grep 一个 id 即可。
-- 所有字段固定顺序，脚本可直接 split；不改变原有 dlog(tag, ...) 的调用语义。
local function traceStart(book, index, reason)
    local n = (Trace.trace_seq or 0) + 1
    Trace.trace_seq = n
    local id = string.format("%s.%03d", os.date("%H%M%S"), n % 1000)
    local name = tostring((book and (book.bookUrl or book.name)) or "-")
    name = name:gsub("[\\/]+$", ""):gsub(".*[/\\]", ""):gsub("%s+", "_")
    Trace.open_trace = id
    Trace.open_trace_t0 = wallClock()
    Trace.open_trace_book = name ~= "" and name or "-"
    Trace.open_trace_chap = tonumber(index) or 0
    Plog.tlog("open.request", "reason=%s", tostring(reason or "open"))
    return id
end
local function traceLine(op, fmt, ...)
    local extra = ""
    if select("#", ...) > 0 and fmt then
        local ok, s = guard(string.format, fmt, ...)
        extra = ok and s or tostring(fmt)
    elseif fmt then
        extra = tostring(fmt)
    end
    return string.format("trace=%s op=%s book=%s chap=%d %s",
        tostring(Trace.open_trace or "-"), tostring(op),
        tostring(Trace.open_trace_book or "-"), tonumber(Trace.open_trace_chap) or 0,
        extra)
end
SHARED.hooks:register("traceStart", "settings_log", traceStart)
M.traceStart = traceStart
M.traceLine = traceLine
M.runtimeVersion = api.runtimeVersion
M.logBoundary = api.logBoundary
SHARED.services.settings_log = api
Plog.setWriter(api.logWrite)
Plog.set(XRead, { traceLine = traceLine })  -- 0.6.255：dlog/tlog 家族出口登记（方法已下沉 core/plog）
end
return M
