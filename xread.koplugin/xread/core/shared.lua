-- xread.koplugin/xread/core/shared.lua — 跨实例共享的运行时状态（唯一一份）。
-- FileManager 与 ReaderUI 是两个插件实例，必须看见同一份「当前在读哪本书」。
-- 0.6.266：本表即状态契约，登记全部字段（含 nil 占位）；未登记的 SHARED.xxx
-- 读写由 lint R8 直接拦下。新增状态先在此登记并写明归属（会话/UI）。
-- 只放进程内一次性状态，不放配置（配置走 SETTINGS_FILE / xread.lua）。
-- 0.7.0：诊断追踪类字段（开书追踪号 / 诊断去重键）搬到 core/trace.lua，
-- 本表只留「决定阅读行为」的会话与 UI 状态：66 → 59 个字段。
local Trace = require("xread.core.trace")
local M = {
    -- 实例与 UI
    client = nil, ui = nil, fm = nil, plugin = nil, settings = nil,
    panel = nil, more_panel = nil, more_panel_sig = nil, home_view = nil, shelf_view = nil,
    catalog_cache_notify = nil, cover_paths = nil,
    -- 当前书籍 / 正文（会话级，退出书籍时清）
    book = nil, books = nil, chapters = nil, index = nil,
    open_path = nil, txt_path = nil, txt_size = nil, doc_path = nil,
    doc_first = nil, doc_last = nil, file_last = nil,
    is_comic = nil, comic_layout = nil, comic_visual = nil, cache_visual = nil,
    zh_mode = "none", read_start = nil, source_cursor = nil,
    local_reading = nil, reloading = nil, doc_switching = nil, doc_switching_gen = nil,
    -- 页脚 / 分页门控
    footer_gate = nil, footer_gate_gen = nil, _footer_painted_text = nil,
    _toc_page_snap = nil,
    -- 换章 / 漫画落点
    _chapter_turning = nil, _chapter_turning_gen = nil,
    _chapter_turn_reason = nil, _chapter_switch_seen = nil,
    _end_turn_path = nil, _end_turn_target = nil, _end_turn_at = nil,
    _comic_land_gen = nil, _comic_land_lock = nil, _comic_open_fork = nil,
    _comic_job = nil, _prefetch_tasks = nil, _next_batch_prefetch_key = nil,
    _chrome_file = nil, _chrome_idx = nil, _ph_skip_net = nil,
    _panel_just_opened = nil, _quick_panel_guard = nil,
    -- 后台任务 / 目录扫描
    _bg_dir_pids = nil, _bg_dir_fail = nil,
    fetchShelfAsync = nil, loginAsync = nil,
    scheduleSilentOrderSync = nil, cancelComicPrefetch = nil, cancelPrefetchCurrent = nil,
    cancelBgDirPrefetch = nil, primeComicSidecar = nil,
    traceStart = nil,
    -- 0.8.26：统一服务命名空间（非会话状态，退出书籍不清）
    services = nil,
    _autotest_jump_done = nil, boot_target_started = nil,
    prev_end_action = nil,
    -- 退出清理入口（方法，见文件末尾 clear_session 定义；占位登记供 R8 校验）
    clear_session = nil,
}
M.services = {}
-- 0.6.267：退出书籍时的会话清理收口到一处。
-- 原来 onCloseDocument / closeBookToHome / closeBookToShelf 各自清一遍，
-- 漏字段就会把上一本的 index / comic_layout 带进下一本（漫画页表算章节号、
-- 目录灰底残留都是这么来的）。这里按「会话级」字段统一清，UI 级字段不动：
-- client / ui / fm / plugin / settings / home_view / shelf_view / panel 等
-- 属于实例与窗口，由各自的创建/关闭路径管理。
local SESSION_FIELDS = {
    -- 0.6.268：books 是书架的列表数据（跨会话），不是阅读会话状态，
    -- 放进来一次 clear_session 就把书架清空（TC-14 books_keep=false）。
    "book", "chapters", "index",
    "open_path", "txt_path", "txt_size", "doc_path",
    "doc_first", "doc_last", "file_last",
    "is_comic", "comic_layout", "comic_visual", "cache_visual",
    "read_start", "source_cursor", "local_reading", "reloading", "doc_switching",
    "doc_switching_gen",
    "footer_gate", "footer_gate_gen", "_footer_painted_text",
    "_toc_page_snap",
    "_chapter_turning", "_chapter_turning_gen", "_chapter_turn_reason",
    "_chapter_switch_seen", "_end_turn_path", "_end_turn_target", "_end_turn_at",
    "_comic_land_gen", "_comic_land_lock", "_comic_open_fork",
    "_comic_job", "_prefetch_tasks", "_next_batch_prefetch_key",
    "_chrome_file", "_chrome_idx", "_ph_skip_net",
    "_panel_just_opened", "_quick_panel_guard",
    "_autotest_jump_done",
}
--- 清掉「当前会话」的全部状态；reason 只用于日志对账。
--- @param reason string|nil
function M.clear_session(reason)
    for _i, key in ipairs(SESSION_FIELDS) do
        M[key] = nil
    end
    Trace.reset()
    if reason ~= nil and _G.logger then
        _G.logger.dbg("xread session cleared:", tostring(reason))
    end
end
return M
