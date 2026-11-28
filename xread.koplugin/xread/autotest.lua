-- 自动演验收锚点统一输出口。
--
-- 此前 11 个文件散落着 60+ 处 `if os.getenv("XREAD_AUTOTEST") then
-- print("[XREAD_AUTOTEST] ...") end`，本模块把这些「测试观测口」收敛到一处：
--   · 环境判断只在这里做一次（enabled）；
--   · 输出前缀 "[XREAD_AUTOTEST] " 只在这里定义一次；
--   · print 后的 stdout 刷新也在这里统一处理。
--
-- 字节级兼容：输出字符串与收敛前逐字一致（含前缀尾随空格、参数顺序、
-- string.format 的格式化结果），外部验收脚本的 grep -qF 断言不受影响。
--
-- 注意：本模块只负责「打印锚点」，`os.getenv("XREAD_AUTOTEST_FLOW"|"_ONCE"|...)`、
-- `== "opentime"` 等控制自动开书/流程走向的业务判断仍在各业务文件里，
-- 不属于锚点，保持原样。

local M = {}

--- 是否处于自动演验收模式。每次调用都读环境变量，与收敛前
--- `if os.getenv("XREAD_AUTOTEST") then` 的行为完全一致（含空串为真的语义）。
function M.enabled()
    return os.getenv("XREAD_AUTOTEST") ~= nil
end

--- 输出一条锚点，s 是已拼好的 tag 内容（不含前缀）。
--- 只在验收模式下打印；生产环境零副作用。
function M.log(s)
    if not M.enabled() then return end
    print("[XREAD_AUTOTEST] " .. tostring(s))
end

--- 格式化输出一条锚点：等价于 M.log(string.format(fmt, ...))，
--- 供原来是 print(string.format("[XREAD_AUTOTEST] ...", ...)) 的调用点使用。
function M.logf(fmt, ...)
    if not M.enabled() then return end
    print(string.format("[XREAD_AUTOTEST] " .. fmt, ...))
end

--- 立即刷新 stdout，便于验收脚本及时 grep 到刚打印的锚点。
function M.flush()
    pcall(function() io.stdout:flush() end)
end

return M
