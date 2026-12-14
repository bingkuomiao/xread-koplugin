-- xread/core/bg_state.lua —— 后台静默缓存「当前任务句柄」的唯一所有者（0.6.286，286-C）。
--
-- 背景：BG 原本是 main.lua 里的一个模块级局部表，经 plugin_host 的 deps 以字符串键
-- 注入 feature_quick_actions，再拆到 quick/close.lua（关书时杀任务）与
-- quick/reader_page.lua。结果是「谁能停掉后台任务」这件事跨三个文件、靠两个字符串键
-- 串起来：任何一侧都能改 job 而不留痕，main 里还得为 startBg 写一句前向声明。
--
-- 现在句柄归本模块：状态（job）在模块里，停止实现（stop_impl）由「后台静默缓存」段
-- 注册——只有那里知道怎么收子进程、怎么写日志。消费方一律走 M.stop(reason)。
local M = { job = nil, stop_impl = nil }

--- 当前任务（可能为 nil）。
function M.get()
    return M.job
end

--- 登记任务（启动/替换前调用）。
function M.set(job)
    M.job = job
    return job
end

--- 只清句柄，不碰进程；清理由 M.stop 的实现负责。
function M.clear()
    M.job = nil
end

--- 是否有正在跑的任务（已停的不算）。
function M.active()
    local job = M.job
    return job ~= nil and not job.stopped
end

--- 停任务。实现在 main 的「后台静默缓存」段注册；未注册时（例如只装了 UI 层）
--- 返回 nil，调用方按「没有任务可停」处理。
function M.stop(reason)
    local fn = M.stop_impl
    if type(fn) ~= "function" then return nil end
    return fn(reason)
end

return M
