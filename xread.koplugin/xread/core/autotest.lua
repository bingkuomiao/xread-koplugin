-- 自动演验收锚点统一输出口。  此前 11 个文件散落着 60+ 处 `if os.getenv("XREAD_AUTOTEST") then
-- print("[XREAD_AUTOTEST] ...") end`，本模块把这些「测试观测口」收敛到一处： · 环境判断只在这里做一次（enabled）；
--   · 输出前缀 "[XREAD_AUTOTEST] " 只在这里定义一次； · print 后的 stdout 刷新也在这里统一处理。 
-- 字节级兼容：输出字符串与收敛前逐字一致（含前缀尾随空格、参数顺序、 string.format 的格式化结果），外部验收脚本的 grep -qF 断言不受影响。 
-- 注意：本模块只负责「打印锚点」，`os.getenv("XREAD_AUTOTEST_FLOW"|"_ONCE"|...)`、
-- `== "opentime"` 等控制自动开书/流程走向的业务判断仍在各业务文件里， 不属于锚点，保持原样。

local Safe = require("xread.core.err").scope("autotest")
local M = {}

--- 可选的第二出口（0.6.138 新增）。
-- 这些锚点原本只是「验收脚本的观测点」，生产环境一个都不输出 —— 用户把 「测试管理 → 前端日志级别」开到「调试」想抓一次完整开书/翻章流程时，
-- 文件里一条流程都看不到。这里留一个 sink 钩子：插件初始化时装上， 锚点除照旧 print（验收模式）外，再交给 sink 决定是否落盘。
-- 由 main.lua 的 initLogTap 安装；未装时为 nil，行为与旧版完全一致。
M.sink = nil

--- 是否处于自动演验收模式。每次调用都读环境变量，与收敛前
--- `if os.getenv("XREAD_AUTOTEST") then` 的行为完全一致（含空串为真的语义）。
function M.enabled()
    return os.getenv("XREAD_AUTOTEST") ~= nil
end

--- 输出一条锚点，s 是已拼好的 tag 内容（不含前缀）。
--- 验收模式下打印；已装 sink 时（打开诊断日志）额外落盘。
function M.log(s)
    local text = tostring(s)
    local sink = M.sink
    if sink then Safe.safe(sink, text) end
    if not M.enabled() then return end
    print("[XREAD_AUTOTEST] " .. text)
end

--- 格式化输出一条锚点：等价于 M.log(string.format(fmt, ...))，
--- 供原来是 print(string.format("[XREAD_AUTOTEST] ...", ...)) 的调用点使用。
function M.logf(fmt, ...)
    local ok, text = Safe.safe(string.format, fmt, ...)
    if not ok then text = tostring(fmt) end
    M.log(text)
end

--- 立即刷新 stdout，便于验收脚本及时 grep 到刚打印的锚点。
function M.flush()
    Safe.safe(function() io.stdout:flush() end)
end

return M
