-- xread/core/settings_log.lua — 设置读写 + 诊断日志（0.6.206 从 main.lua 首批拆出）
--
-- 两块耦合很紧：saveSetting 要把 log_level/debug_log 同步给日志分流器，
-- 所以放在同一模块里，log_tap 不再是 main.lua 的局部状态。
local logger = require("logger")
local util = require("util")
local WallClock = require("xread.core.wall_clock")
local Paths = require("xread.core.paths")
local Plog = require("xread.core.plog")
local Err = require("xread.core.err")
local Trace = require("xread.core.trace")
local guard = Err.scope("settings", "settings.guard").safe
local function probe(fn, ...) return Err.probe("settings", "settings.probe", fn, ...) end
local wallClock = WallClock.now

local M = {}

function M.setup(env)
    local XRead = env.XRead
    local SHARED = env.SHARED
    local BOOK_DIR = Paths.bookDir()
    local DIAG_DIR = Paths.diagDir()

-- ---------- 设置读写 ----------
-- 日志分流器状态（定义提前到这里：saveSetting 要把新级别同步给它，见下）
local log_tap = {}

function XRead:getSetting(key, default)
    local v = self.settings:readSetting(key)
    if (v == nil or v == "") and key == "catalog_ttl" then
        -- 0.6.159（D25）：旧键 chapter_cache_ttl 只管「目录 JSON 的新鲜度」，
        -- 名字一直让人以为是正文缓存寿命。改名为 catalog_ttl，并在首次读取时搬家：
        -- 读旧值 → 写新键 → 删旧键；只搬一次，之后照常读新键。
        local old = self.settings:readSetting("chapter_cache_ttl")
        if old ~= nil and old ~= "" then
            guard(function()
                self.settings:saveSetting("catalog_ttl", old)
                self.settings:delSetting("chapter_cache_ttl")
                self.settings:flush()
            end)
            guard(function() logger.info("xread migrate setting chapter_cache_ttl->catalog_ttl old=" .. tostring(old)) end)
            v = old
        end
    end
    if v == nil or v == "" then return default end
    return v
end

function XRead:saveSetting(key, value)
    local old = nil
    guard(function() old = self.settings:readSetting(key) end)
    -- 0.7.48：值没变就不写盘/flush/记日志（诊断中地址页退出曾连续 4 次同值落盘）。
    if old == value then return end
    self.settings:saveSetting(key, value)
    self.settings:flush()
    -- 日志级别的读方是分流器共用的那一份 settings（FM / ReaderUI 各有一个实例，
    -- 各持一份 data）。改完顺手同步过去，否则另一个实例仍然按旧值决定写不写。
    if key == "log_level" or key == "debug_log" then
        local shared = log_tap.settings
        if shared and shared ~= self.settings and shared.data then
            shared.data[key] = value
        end
    end
    -- 0.6.153：每个设置项落一条「键/旧值/新值」日志。
    -- 之前只记业务动作，缓存管理里点额度、预加载章节、目录有效期这些
    -- 纯配置项在 xread_debug.log 里查不到任何痕迹。密码类键不回显明文。
    guard(function()
        if key == "log_level" or key == "debug_log" then
            -- 这两项决定「写不写日志」，先按新级别同步再记，否则调到「警告」后
            -- 这条自身也会被过滤掉，看不到「改成了什么」。
            local shared = log_tap.settings
            if shared and shared.data then shared.data[key] = value end
        end
        local SECRET_KEYS = { password = true, passwd = true, token = true, auth = true }
        local new_s = tostring(value)
        local old_s = tostring(old)
        if SECRET_KEYS[key] then
            new_s = new_s ~= "" and "***" or ""
            old_s = old_s ~= "" and "***" or ""
        end
        logger.info("xread setting key=" .. tostring(key)
            .. " old=" .. old_s .. " new=" .. new_s)
    end)
end

-- ---------- 调试日志（0.6.120；0.6.131 改成三档级别）----------
-- 「测试管理 → 前端日志级别」：调试 / 正常 / 警告，三个都不选 = 关闭。
--   调试 = 警告 + 正常 + 调试（含翻章、目录点击这类流水，最啰嗦）
--   正常 = 警告 + 正常（默认关注的诊断）
--   警告 = 只记失败/降级（日志最小，专治「出事时只想看错误」）
-- 落盘到 <dataDir>/xread-diag/xread_debug.log（0.7.19 起；旧版在 xread_books/ 下）；
-- 关闭时 dlog 直接返回，零 IO。
-- 级别只影响「写不写这一行」，不改任何业务行为。
--
-- 0.6.136：插件里 90 多处诊断日志走的是 KOReader 的 logger.*（只 io.write 到启动
-- 终端，任何情况下都不落 xread_debug.log）——用户按「调试」抓日志，文件里只有
-- dlog* 那寥寥几行，其余全在终端里，等于抓不到。这里给全局 logger 装一个分流器：
-- 以 xread / [XRead] 开头的行，除照常进控制台外，再按当前级别追加落盘。
-- logger.dbg 在没开 KOReader DEBUG 时是 noop（控制台什么都不打），分流器仍会在
-- 「调试」级别把它写进文件——正是想要的效果。
local LOG_LEVEL_RANK = { debug = 3, normal = 2, warn = 1 }
-- 只接管本插件自己的输出，KOReader 与其它插件的日志一条都不碰
local LOG_TAP_PREFIX = { "xread", "[XRead]", "[XRead]" }
-- log_tap 已在「设置读写」前声明（saveSetting 要同步级别）

-- 0.6.205：清除诊断日志（含 .1 轮转）。
-- 返回释放的字节数；只删文件、不立刻重建，避免「清了又写一行」看起来没清干净。
function XRead:clearDebugLog()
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
    -- 清完先静音：后续任何 xread 日志（含退出流程）不再重建文件，
    -- 直到下次启动 initLogTap 时自动恢复。
    log_tap.mute = true
    -- 控制台留痕即可，不写回文件
    local raw = log_tap.raw and log_tap.raw.info
    if type(raw) == "function" then
        guard(raw, "xread diag", string.format("clear_log freed=%d", freed))
    end
    return freed
end

-- 级别的唯一读法：所有实例都看 log_tap.settings 那一份，避免两个 XRead 实例
-- 各自缓存 settings 造成的「一个开了、另一个还以为关着」。
local function log_level_of(settings)
    if not settings then return nil end
    local ok, lv = guard(function()
        local v = tostring(settings:readSetting("log_level") or "")
        if LOG_LEVEL_RANK[v] then return v end
        -- 向后兼容 0.6.120~0.6.130 的开关：老配置 debug_log=1 视为「正常」
        if tostring(settings:readSetting("debug_log") or "0") == "1" then return "normal" end
        return nil
    end)
    if ok then return lv end
    return nil
end

-- 当前级别："debug" | "normal" | "warn" | nil(关闭)
function XRead:debugLogLevel()
    return log_level_of(log_tap.settings or self.settings)
end

function XRead:debugLogEnabled()
    return self:debugLogLevel() ~= nil
end

-- 诊断日志单文件上限：超过就把当前文件挪成 .1（只保留 .1 一份，再满直接覆盖）。
local LOG_MAX_BYTES = 2 * 1024 * 1024
local LOG_CHECK_EVERY = 256 * 1024   -- 累计写入这么多字节才 stat 一次，避免每行 IO

-- 0.7.19：运行期体积轮转。以前只在启动时查一次大小，长时间开着「调试」级别
-- （一次会话写几小时）日志能涨到几十 MB 且从不轮转；现在每累计写 256KB 检查一次。
local function rotate_log_if_needed()
    local path = log_tap.path
    if not path then return end
    local f = io.open(path, "r")
    if not f then return end
    local size = f:seek("end")
    f:close()
    if size and size > LOG_MAX_BYTES then
        os.remove(path .. ".1")
        os.rename(path, path .. ".1")
    end
end

-- 追加一行到诊断日志。逐行 open/close（不常驻句柄）：用户 rm 掉文件后能立刻重建，
-- 也不会因为句柄指向已删除的 inode 而「写了看不见」。
local function log_append(text, body)
    local path = log_tap.path
    if not path or log_tap.mute then return end
    local f = io.open(path, "a")
    if not f then return end
    guard(function()
        f:write(text, "\n")
    end)
    f:close()
    -- 运行期轮转：按累计写入量隔一段查一次大小（见 rotate_log_if_needed）
    log_tap.written = (log_tap.written or 0) + #text + 1
    if log_tap.written >= LOG_CHECK_EVERY then
        log_tap.written = 0
        guard(rotate_log_if_needed)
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

-- 在 init 里调一次。装了之后插件所有 logger.* 都会进诊断日志文件。
function XRead:initLogTap()
    log_tap.settings = self.settings
    log_tap.path = Paths.debugLogPath()
    log_tap.mute = false -- 清除置于本轮静音，重启恢复
    if log_tap.installed then return end
    log_tap.installed = true
    guard(function() util.makePath(BOOK_DIR) end)
    -- 0.7.19：诊断目录（日志 + 诊断包）独立成 <data>/xread-diag/
    guard(function() util.makePath(DIAG_DIR) end)
    -- 老版本日志在 xread_books/ 下：升级后首次启动搬过来，别让上一段现场丢掉
    guard(function()
        local cur = Paths.debugLogPath()
        local legacy = BOOK_DIR .. "/xread_debug.log"
        local f = io.open(cur, "r")
        if f then f:close() return end
        for _i, suffix in ipairs({ "", ".1" }) do
            local op = legacy .. suffix
            local of = io.open(op, "r")
            if of then
                of:close()
                os.rename(op, cur .. suffix)
            end
        end
    end)
    -- 启动顺手清旧诊断包（只保留最近几份），避免一年下来堆满数据目录
    guard(function()
        local ok_d, D = probe(require, "xread.core.diag")
        if ok_d and D and D.cleanup then D.cleanup() end
    end)
    -- 0.6.176：每次启动先写一行「会话头」：版本 + 数据目录。
    -- 用户只把 xread_debug.log 发过来，也能确认是哪一版、日志是否完整。
    guard(function()
        local ver = "?"
        guard(function()
            local ok_m, meta = probe(dofile, tostring(self.path) .. "/_meta.lua")
            if ok_m and type(meta) == "table" and meta.version then ver = tostring(meta.version) end
        end)
        log_append(string.format("%s === session start version=%s data=%s",
            os.date("[%m-%d %H:%M:%S]"), ver, tostring(BOOK_DIR)))
        log_append("=== 开关：设置→测试管理→前端日志级别。调试=全流程；正常=里程碑+警告；警告=仅失败")
        log_append("=== 页脚排查：grep footer_title / footer_page / footer_refresh / page_turn / footer_gate")
    end)
    log_tap.raw = {
        info = logger.info, warn = logger.warn, err = logger.err, dbg = logger.dbg,
    }
    -- 启动时先做一次体积保护（超过 2MB 挪成 .1 再继续写）；运行期由 log_append 里的
    -- 累计字节数触发 rotate_log_if_needed（0.7.19）
    log_tap.written = 0
    guard(rotate_log_if_needed)
    local function apply()
        local raw = log_tap.raw or {}
        logger.info = log_tap_make("info", 2, raw.info)
        logger.warn = log_tap_make("warn", 1, raw.warn)
        logger.err  = log_tap_make("err",  1, raw.err)
        logger.dbg  = log_tap_make("dbg",  3, raw.dbg)
    end
    log_tap.apply = apply
    apply()
    -- 0.6.259：[ERR] 无条件落盘（与「前端日志级别」无关）。级别只决定流水日志，
    -- 错误是故障现场，导出包里必须能看到。
    Err.file_sink = function(line)
        if log_tap.mute or not log_tap.path then return end
        local body = tostring(line)
        -- 0.7.13：去重。logger.warn("xread " .. body) 这一路和本 sink 写的是**同一个文件**，
        -- 所以每条 [ERR] 都被完整写两遍（[warn] xread [ERR] … + [ERR] …），
        -- 栈的每一行也一样。刚由 logger 落盘过的同一段正文不再重复写。
        local last = log_tap.last_write
        if last and (os.time() - (last.at or 0)) <= 2
            and tostring(last.body or ""):find(body, 1, true) then
            return
        end
        log_append(string.format("%s %s", os.date("[%m-%d %H:%M:%S]"), body), body)
    end
    -- 0.6.138：把验收锚点接进诊断日志。119 处 Autotest.log/logf 覆盖了
    -- 开书、目录、正文抓取、后台补章、跳章、跨章、缓存、书架刷新这些流程，
    -- 但它们以前只在 XREAD_AUTOTEST 下 print，用户在「调试」级别抓到的
    -- 日志里一条流程都没有。sink 按「调试」级别落盘（高频流水，正常级别太吵），
    -- 关键里程碑仍由 dlog/dlogw 另行记一条。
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

-- 内部出口：need 是这条日志的最低级别
function XRead:_logWrite(need, tag, fmt, ...)
    local cur = self:debugLogLevel()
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

-- ---------- 结构化诊断：一次开书一个 trace_id（0.6.196） ----------
-- 目标：一条 `trace=<id> op=<op> book=<slug> chap=<n> k=v` 的行就能把
-- open.request → open.written → open.show / sync.submit 串起来，grep 一个 id 即可。
-- 所有字段固定顺序，脚本可直接 split；不改变原有 dlog(tag, ...) 的调用语义。
function XRead:traceStart(book, index, reason)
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

function XRead:_traceLine(op, fmt, ...)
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

Plog.set(XRead)  -- 0.6.255：dlog/tlog 家族出口登记（方法已下沉 core/plog）
end

return M
