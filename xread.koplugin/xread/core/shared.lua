-- xread.koplugin/xread/core/shared.lua — 显式所有权容器：services / runtime / session / tasks / hooks。
-- 顶层只允许登记对象；各对象字段由 FIELDS 声明并封口，alias 写入未登记字段会直接报错（lint R8/R11）。
local Trace = require("xread.core.trace")
local FIELDS = {
    runtime = { "client", "ui", "ui_source", "ui_at", "fm", "plugin", "settings", "panel", "more_panel", "more_panel_sig", "home_view", "shelf_view", "home_content_sig", "cover_paths", "books", "zh_mode", "boot_target_started", "prev_end_action" },
    session = { "book", "chapters", "index", "open_path", "txt_path", "txt_size", "doc_path", "doc_first", "doc_last", "file_last", "is_comic", "comic_layout", "comic_visual", "cache_visual", "read_start", "source_cursor", "local_reading", "reloading", "_footer_painted_text", "_toc_page_snap", "_chapter_switch_seen", "_chrome_file", "_chrome_idx", "_autotest_jump_done" },
    tasks = { "doc_switching", "doc_switching_gen", "footer_gate", "footer_gate_gen", "_chapter_turning", "_chapter_turning_gen", "_chapter_turn_reason", "_end_turn_path", "_end_turn_target", "_end_turn_at", "_comic_land_gen", "_comic_land_lock", "_comic_open_fork", "_comic_job", "_prefetch_tasks", "_next_batch_prefetch_key", "_ph_skip_net", "_panel_just_opened", "_quick_panel_guard", "_bg_dir_pids", "_bg_dir_fail" },
    hooks = { "fetchShelfAsync", "loginAsync", "scheduleSilentOrderSync", "cancelComicPrefetch", "cancelPrefetchCurrent", "cancelBgDirPrefetch", "primeComicSidecar", "traceStart", "catalog_cache_notify" },
}
local function owned(name, methods)
    local allowed = {}
    for _, key in ipairs(FIELDS[name]) do allowed[key] = true end
    return setmetatable({}, {
        __index = function(_, key)
            if allowed[key] then return nil end
            if methods and methods[key] then return methods[key] end
            error("xread: unregistered SHARED." .. name .. "." .. tostring(key), 2)
        end,
        __newindex = function(_, key, value)
            if not allowed[key] then error("xread: unregistered SHARED." .. name .. "." .. tostring(key), 2) end
            rawset(_, key, value)
        end,
    })
end
local M
local METHODS = {
    runtime = {
        set_ui = function(self, ui, source)
            self.ui = ui
            if ui then self.ui_source = tostring(source or "?"); self.ui_at = os.time()
            else self.ui_source, self.ui_at = nil, nil end
        end,
        clear_ui = function(self, ui)
            if ui ~= nil and self.ui ~= ui then return false end
            self:set_ui(nil)
            return true
        end,
    },
    session = {
        bind = function(self, book, index) self.book = book; self.index = tonumber(index) or nil end,
        clear_context = function(self) self.book, self.index = nil, nil end,
    },
    tasks = {},
}
function METHODS.tasks.clear_session(self)
    for _, key in ipairs(FIELDS.tasks) do
        if key ~= "_bg_dir_pids" and key ~= "_bg_dir_fail" then self[key] = nil end
    end
end
function METHODS.session.clear(self, reason)
    for _, key in ipairs(FIELDS.session) do self[key] = nil end
    M.tasks:clear_session()
    Trace.reset()
    if reason ~= nil and _G.logger then _G.logger.dbg("xread session cleared:", tostring(reason)) end
end
M = { services = {}, runtime = owned("runtime", METHODS.runtime), session = owned("session", METHODS.session), tasks = owned("tasks", METHODS.tasks), hooks = owned("hooks") }
setmetatable(M, {
    __index = function(_, key) error("xread: unregistered SHARED." .. tostring(key), 2) end,
    __newindex = function(_, key) error("xread: unregistered SHARED." .. tostring(key), 2) end,
})
return M