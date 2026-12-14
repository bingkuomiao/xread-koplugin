-- xread.koplugin/xread/core/trace.lua — 诊断追踪状态（0.7.0 从 SHARED 拆出）
-- 这 7 个字段只有诊断用途：settings_log 记开书追踪号、diag/err 打日志时读、
-- comic_landing 记「这一屏诊断过没有」。没有任何阅读行为靠它们判定，
-- 但原来和「当前在读哪本书」一起挤在 SHARED 里，让那份状态契约（R8 登记表）
-- 从 66 个字段起步，谁也不敢删。
-- 放在模块表里同样是跨实例共享（KOReader 的 require 有缓存，FileManager 与
-- ReaderUI 看到同一张表），所以搬家不影响 diag 联调时的可见性。
local M = {
    -- 当前一次开书的追踪号（settings_log 生成，err/diag 的日志行里带上）
    open_trace = nil,
    open_trace_book = nil,
    open_trace_chap = nil,
    open_trace_t0 = nil,
    trace_seq = nil,
    -- 「这一屏/这一章」诊断是否已经打过，避免同一屏重复刷日志
    _diag_page_key = nil,
    _diag_title_key = nil,
}

--- 换书/退出书籍时清空（由 core/shared.clear_session 调用，保持原来一次会话一清的口径）。
function M.reset()
    M.open_trace, M.open_trace_book, M.open_trace_chap, M.open_trace_t0 = nil, nil, nil, nil
    M.trace_seq = nil
    M._diag_page_key, M._diag_title_key = nil, nil
end

return M
