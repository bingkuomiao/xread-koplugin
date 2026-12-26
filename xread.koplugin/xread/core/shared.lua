-- xread.koplugin/xread/core/shared.lua — 显式所有权容器：services / runtime / session / tasks / hooks。
-- session 按 epoch 整体替换对象；runtime/session/tasks 只暴露 get/set；tasks 写入必须声明 owner。
local Trace = require("xread.core.trace")
local FIELDS = {
    runtime = { "client", "ui", "ui_source", "ui_at", "fm", "plugin", "settings", "panel", "more_panel", "more_panel_sig", "home_view", "shelf_view", "cover_paths", "books", "zh_mode", "boot_target_started", "prev_end_action", "bg_dir_pids", "bg_dir_fail", "shelf_page" },
    session = { "book", "chapters", "index", "open_path", "txt_path", "txt_size", "doc_path", "doc_first", "doc_last", "file_last", "is_comic", "comic_layout", "comic_visual", "cache_visual", "read_start", "source_cursor", "local_reading", "reloading", "_footer_painted_text", "_toc_page_snap", "_chapter_switch_seen", "_chrome_file", "_chrome_idx", "_autotest_jump_done" },
    tasks = { "doc_switching", "doc_switching_gen", "footer_gate", "footer_gate_gen", "_chapter_turning", "_chapter_turning_gen", "_chapter_turn_reason", "_end_turn_path", "_end_turn_target", "_end_turn_at", "_comic_land_gen", "_comic_land_lock", "_comic_open_fork", "_comic_job", "_prefetch_tasks", "_next_batch_prefetch_key", "_ph_skip_net", "_panel_just_opened", "_quick_panel_guard" },
    hooks = {},
}
local HOOK_NAMES = { fetchShelfAsync = true, loginAsync = true, scheduleSilentOrderSync = true, cancelComicPrefetch = true, cancelPrefetchCurrent = true, cancelBgDirPrefetch = true, primeComicSidecar = true, traceStart = true, catalog_cache_notify = true }
local TASK_OWNER_GROUPS = { open_flow = { "doc_switching", "doc_switching_gen", "footer_gate", "footer_gate_gen" }, chapter_turn = { "_chapter_turning", "_chapter_turning_gen", "_chapter_turn_reason", "_end_turn_path", "_end_turn_target", "_end_turn_at" }, comic_landing = { "_comic_land_gen", "_comic_land_lock" }, comic_prefetch = { "_comic_open_fork", "_comic_job" }, prefetch = { "_prefetch_tasks", "_next_batch_prefetch_key", "_ph_skip_net" }, toolbar = { "_panel_just_opened", "_quick_panel_guard" } }
local TASK_OWNERS = {}
for owner, keys in pairs(TASK_OWNER_GROUPS) do for _, key in ipairs(keys) do TASK_OWNERS[key] = owner end end
local HOOKS, HOOK_OWNER = {}, {}
local STATE = { runtime = {}, session = {}, tasks = {}, epoch = 0 }
local M
local function allowed(ns, key) for _, item in ipairs(FIELDS[ns]) do if item == key then return true end end return false end
local function guard(ns, key) if not allowed(ns, key) then error("xread: unknown SHARED." .. ns .. "." .. tostring(key), 2) end end
local function state(ns) return STATE[ns] end
local function get(ns, key) guard(ns, key); return state(ns)[key] end
local function set(ns, key, value) guard(ns, key); state(ns)[key] = value end
local function facade(ns, methods)
    return setmetatable(methods, {
        __index = function(_, key) error("xread: direct field access removed: SHARED." .. ns .. "." .. tostring(key) .. " (use :get/:set)", 2) end,
        __newindex = function(_, key) error("xread: direct field write removed: SHARED." .. ns .. "." .. tostring(key) .. " (use :set)", 2) end,
    })
end
local METHODS = {
    runtime = {
        get = function(_, key) return get("runtime", key) end,
        set = function(_, key, value) set("runtime", key, value) end,
        set_ui = function(self, ui, source) self:set("ui", ui); self:set("ui_source", ui and tostring(source or "?") or nil); self:set("ui_at", ui and os.time() or nil) end,
        clear_ui = function(self, ui) if ui ~= nil and self:get("ui") ~= ui then return false end self:set_ui(nil); return true end,
    },
    session = {
        get = function(_, key) return get("session", key) end,
        set = function(_, key, value) set("session", key, value) end,
        epoch = function(_) return STATE.epoch end,
        bind = function(self, book, index) self:set("book", book); self:set("index", tonumber(index) or nil) end,
        clear_context = function(self) self:set("book", nil); self:set("index", nil) end,
        clear = function(self, reason) STATE.epoch = STATE.epoch + 1; STATE.session = {}; M.tasks:clear_session(); Trace.reset(); if reason ~= nil and _G.logger then _G.logger.dbg("xread session cleared:", tostring(reason)) end end,
    },
    tasks = {
        get = function(_, key) guard("tasks", key); return STATE.tasks[key] end,
        owner = function(_, key) guard("tasks", key); return TASK_OWNERS[key] end,
        set = function(_, owner, key, value) guard("tasks", key); local expected = TASK_OWNERS[key]; if owner ~= expected then error("xread: SHARED.tasks owner conflict: " .. tostring(key) .. " (" .. tostring(owner) .. " vs " .. tostring(expected) .. ")", 2) end; STATE.tasks[key] = value end,
        clear_owner = function(_, owner) local cleared = 0; for _, key in ipairs(TASK_OWNER_GROUPS[owner] or {}) do if STATE.tasks[key] ~= nil then STATE.tasks[key] = nil; cleared = cleared + 1 end end; return cleared end,
        clear_session = function(_) STATE.tasks = {}; return true end,
    },
    hooks = {
        register = function(_, name, owner, fn) if not HOOK_NAMES[name] then error("xread: unknown SHARED hook " .. tostring(name), 2) end; if type(owner) ~= "string" or owner == "" or type(fn) ~= "function" then error("xread: invalid SHARED hook registration: " .. tostring(name), 2) end; if HOOKS[name] and HOOK_OWNER[name] ~= owner then error("xread: SHARED hook owner conflict: " .. name .. " (" .. tostring(HOOK_OWNER[name]) .. " vs " .. owner .. ")", 2) end; HOOKS[name], HOOK_OWNER[name] = fn, owner end,
        get = function(_, name) if not HOOK_NAMES[name] then return nil end return HOOKS[name] end,
        has = function(_, name) return HOOKS[name] ~= nil end,
        owner = function(_, name) return HOOK_OWNER[name] end,
        call = function(_, name, ...) local fn = HOOKS[name]; if fn then return fn(...) end end,
        clear = function(_, name, owner) if not HOOKS[name] then return true end if owner ~= nil and HOOK_OWNER[name] ~= owner then return false end HOOKS[name], HOOK_OWNER[name] = nil, nil; return true end,
    },
}
M = { services = {}, runtime = facade("runtime", METHODS.runtime), session = facade("session", METHODS.session), tasks = facade("tasks", METHODS.tasks), hooks = facade("hooks", METHODS.hooks) }
setmetatable(M, { __index = function(_, key) error("xread: unregistered SHARED." .. tostring(key), 2) end, __newindex = function(_, key) error("xread: unregistered SHARED." .. tostring(key), 2) end })
return M