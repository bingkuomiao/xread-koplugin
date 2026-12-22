-- xread.koplugin/xread/core/plog.lua
-- 0.6.282：日志唯一入口。dlog/dlogw/dlogd/tlog/tlogd 五个包装全部走 emit()，
-- 统一受「级别闸 + 可选 sink」控制；默认 trace 级别，输出行为与旧实现完全一致。
local trace_line
local writer              -- 0.8.26：诊断日志只走服务写入钩子
local level = "trace"     -- off / normal / debug / trace
local sink                -- 可选：日志重定向钩子（诊断导出/测试注入）
local function allowed(need)
    if level == "off" then return need == "warn" end
    if need == "debug" then return level == "debug" or level == "trace" end
    if need == "trace" then return level == "trace" end
    return true
end
local function emit(need, tag, fmt, ...)
    if sink then sink(need, tag, fmt, ...) end
    if not allowed(need) then return end
    if writer then return writer(need, tag, fmt, ...) end
end
local function format_trace(op, fmt, ...)
    return trace_line and trace_line(op, fmt, ...) or ""
end
local function trace(level_name, op, fmt, ...)
    if sink then sink(level_name, "diag", op, fmt, ...) end
    if not allowed(level_name) then return end
    if writer then return writer(level_name, "diag", format_trace(op, fmt, ...)) end
end
local M = {}
function M.set(_cls, hooks) trace_line = hooks and hooks.traceLine or nil end
function M.setWriter(fn) writer = (type(fn) == "function") and fn or nil end
function M.traceLine(op, fmt, ...) return format_trace(op, fmt, ...) end
function M.setLevel(l)
    if l == "off" or l == "normal" or l == "debug" or l == "trace" then level = l end
end
function M.getLevel() return level end
function M.setSink(fn) sink = fn end
function M.dlog(tag, fmt, ...) return emit("normal", tag, fmt, ...) end
function M.dlogw(tag, fmt, ...) return emit("warn", tag, fmt, ...) end
function M.dlogd(tag, fmt, ...) return emit("debug", tag, fmt, ...) end
function M.tlog(op, fmt, ...) return trace("normal", op, fmt, ...) end
function M.tlogd(op, fmt, ...) return trace("debug", op, fmt, ...) end
return M
