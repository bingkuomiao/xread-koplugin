-- xread/core/plugin_host.lua
-- 0.6.216（P0）：插件组合根的最小版本。
--
-- 215 的现状是 main.lua 与 feature_home/feature_book_settings 分散调用 17 个
-- M.install(env)，每个模块都把方法挂回同一个 XRead。代码虽然拆了文件，但
-- “谁在什么时候装配谁”仍然散落在入口与 feature 内部。
--
-- 本模块只做第一步：把核心基础设施模块的装配收进一张显式清单，main.lua 不再
-- 逐个 require + install。它不替换 224 个方法，也不改各模块内部实现；后续批次
-- 再把 feature 模块迁进来，逐步把 install 数量压到 ≤10。
local M = {}
local Err = require("xread.core.err")
-- 0.6.285（285-B）：依赖 token 契约。
-- 原先 25 个依赖键全部由 main.lua 头部 `local x = LocalUtil.x` 的别名现拼，
-- 其中 18 个纯粹是转发：每个键在 main 里写两遍（别名 + 注入），漏一个要到
-- mount 时才报错，报错只给 key 名不给归属。这里按**来源**把 token 分成两层：
--   LOCAL_TOKENS —— 由 core/local_util / core/err 派生，host 从 env.LocalUtil 与 Err 一次性展开；
--   其余         —— 真有归属（宿主类 / 单例 / 可变状态 / 独立模块），必须由 main 注入。
-- main 的装配面因此从 25 键收到 8 键，且新增依赖必须先在下面登记才能用。
local LOCAL_TOKENS = {
    "reapSubProcess", "display_address", "pageChapterIndex", "chapterTitleAgrees",
    "chapterHtmlHead", "chapterBlock", "bookCacheStem", "removeBookCacheFiles",
    "comicMarkPath", "writeComicMark", "isComicBook", "isComic", "fileSize", "hotReload",
    "disableEndPopup", "restoreEndPopup", "now_ms", "readable_error",
    "readable_error_parts",
}
local ERR_TOKENS = { readable_error = true, readable_error_parts = true }
local LOCAL_SET = {}
for _i, key in ipairs(LOCAL_TOKENS) do LOCAL_SET[key] = true end
local function is_local(key)
    return LOCAL_SET[key] == true
end
--- 把 LocalUtil / Err 里的纯转发键展开成 env 的同名键。
--- env 里已给的键优先（验收可以覆盖单个实现）；没有来源时原样返回，
--- 后面 build_env 的缺键校验会报出「应由 LocalUtil/Err 提供」的明确原因。
local function expand_local(env)
    local lu = env and env.LocalUtil
    if type(lu) ~= "table" then return env end
    local out = {}
    for k, v in pairs(env) do out[k] = v end
    for _i, key in ipairs(LOCAL_TOKENS) do
        if out[key] == nil then out[key] = ERR_TOKENS[key] and Err[key] or lu[key] end
    end
    return out
end
--- 验收接口：由 LocalUtil 展开的 token 名（顺序稳定，供用例逐字比对）。
function M.local_tokens()
    local out = {}
    for _i, key in ipairs(LOCAL_TOKENS) do out[#out + 1] = key end
    return out
end
-- 每个 spec 只声明真正需要的依赖，避免把整个 main 环境无差别注入。
local CORE_SPECS = {
    {
        name = "settings_log",
        module = "xread.core.settings_log",
        deps = { "XRead", "SHARED" },
    },
    {
        name = "backend",
        module = "xread.net.backend",
        deps = { "XRead", "BackendProbe", "MessageBox", "readable_error", "SHARED",
            "readable_error_parts", "ActivityStatus", "now_ms" },
    },
    {
        name = "more_panel",
        module = "xread.panels.more_panel",
        deps = { "XRead", "SHARED" },
    },
    {
        name = "cover_pipeline",
        module = "xread.cache.cover_pipeline",
        deps = { "XRead", "SHARED" },
    },
    {
        name = "reader_toolbar_ui",
        module = "xread.reader.reader_toolbar_ui",
        deps = { "XRead", "SHARED", "fileSize", "BackendProbe" },
    },
}
local function build_env(env, keys)
    local out = {}
    for _i, key in ipairs(keys) do out[key] = env[key] end
    return out
end
local function mount(specs, env, tag, verb)
    verb = verb or "install"
    for _i, spec in ipairs(specs) do
        local ok, mod = Err.safe("misc", "host.require", nil, require, spec.module)
        if not ok then
            error(string.format("plugin_host: require %s failed: %s", spec.module, tostring(mod)))
        end
        if type(mod[verb]) ~= "function" then
            error(string.format("plugin_host: %s has no %s()", spec.module, verb))
        end
        local deps = build_env(env, spec.deps)
        for _j, key in ipairs(spec.deps) do
            if deps[key] == nil then
                local from = is_local(key) and "（应由 LocalUtil/Err 提供）" or "（应由 main 注入）"
                error(string.format("plugin_host: missing dep %q for %s %s",
                    key, spec.name, from))
            end
        end
        local ok_install, err = Err.safe("misc", "host." .. verb, nil, mod[verb], deps)
        if ok_install then spec.instance = mod end
        if not ok_install then
            error(string.format("plugin_host: %s %s failed: %s", verb, spec.name, tostring(err)))
        end
    end
    return tag
end
function M.set_ui_hooks(h)
    for _i, spec in ipairs(CORE_SPECS) do
        local mod = spec.instance
        if mod and mod.set_ui then mod.set_ui{ repaint = h and h.repaint, progress_toast = h and h.progress_toast, layout = h and h.layout } end
    end
end
--- 装配核心基础设施模块。必须在 XRead:init() 之前调用：
--- settings_log 的 initLogTap 是 init 的第一件事，backend 提供探活/鉴权入口。
function M.mount_core(env)
    return mount(CORE_SPECS, expand_local(env), "core", "setup")
end
--- 供验收与后续批次使用：当前组合根负责的模块名。
function M.core_modules()
    local names = {}
    for _i, spec in ipairs(CORE_SPECS) do names[#names + 1] = spec.name end
    return names
end
-- 0.6.239（P0）：feature 模块的装配也收进这张表。
-- 每个 spec 的 deps 键必须与 main.lua 注入的字面键同名；缺键直接报错，
-- 避免 feature 拿到 nil 之后在运行期才崩（少注入依赖是最隐蔽的装配事故）。
local FEATURE_SPECS = {
    { name = "feature_home", module = "xread.feature.feature_home",
      deps = { "XRead", "SHARED", "BackendProbe", "Ctx", "LocalUtil" } },
    { name = "feature_font", module = "xread.feature.feature_font",
      deps = { "XRead", "SHARED" } },
    { name = "feature_quick_actions", module = "xread.feature.feature_quick_actions",
      -- 0.6.286（286-C）：BG / stopBg 已归 xread/bg_state，feature 自己 require。
      deps = { "XRead", "SHARED", "Ctx", "pageChapterIndex",
               "chapterTitleAgrees", "fileSize", "disableEndPopup", "restoreEndPopup",
               "hotReload" } },
    { name = "feature_menus", module = "xread.feature.feature_menus",
      deps = { "XRead", "SHARED", "Context", "PAGE_MODES", "now_ms", "readable_error",
               "display_address", "Net", "AsyncHttp" } },
    { name = "feature_book_settings", module = "xread.feature.feature_book_settings",
      deps = { "XRead", "SHARED", "chapterHtmlHead", "chapterBlock", "fileSize",
               "hotReload", "isComicBook", "LocalUtil" } },
    -- 0.6.286（286-D）：书架/目录 UI 壳从 main 搬到 xread/host/，只依赖宿主类。
    { name = "shelf_ui", module = "xread.host.shelf_ui", deps = { "XRead" } },
    -- 0.6.288：catalog 接住 Ctx（章节缓存状态 / 目录灰底两个委托下沉进来了）
    { name = "catalog", module = "xread.host.catalog", deps = { "XRead", "Ctx" } },
    { name = "bg_cache", module = "xread.session.bg_cache", deps = { "XRead" } },
    { name = "prefetch", module = "xread.session.prefetch", deps = { "XRead" } },
    { name = "open_chapter", module = "xread.session.open_chapter", deps = { "XRead" } },
    { name = "open_book", module = "xread.session.open_book", deps = { "XRead" } },
    { name = "feature_book_cache", module = "xread.feature.feature_book_cache",
      deps = { "XRead", "SHARED", "bookCacheStem",
               "removeBookCacheFiles", "fileSize", "readable_error",
               "readable_error_parts", "reapSubProcess", "writeComicMark",
               "isComicBook", "comicMarkPath" } },
}
--- 装配全部 feature 模块。装配完成的模块只把方法挂回 XRead，不产生运行期副作用，
--- 所以整表可以在 main.lua 末尾统一执行（此前六处分散在文件中段）。
function M.mount_features(env)
    return mount(FEATURE_SPECS, expand_local(env), "features", "setup")
end
--- 验收接口：必须由 main 注入的 token 名（去重、按出现顺序）。
--- 不在 LOCAL_TOKENS 里的键就是「真有归属」的那几个，落在 main 的 mount 调用里。
function M.host_tokens()
    local seen, out = {}, {}
    for _, specs in ipairs({ CORE_SPECS, FEATURE_SPECS }) do
        for _i, spec in ipairs(specs) do
            for _j, key in ipairs(spec.deps) do
                if not is_local(key) and not seen[key] then
                    seen[key] = true
                    out[#out + 1] = key
                end
            end
        end
    end
    return out
end
--- 供验收使用：组合根当前覆盖的 feature 名。
function M.feature_modules()
    local names = {}
    for _i, spec in ipairs(FEATURE_SPECS) do names[#names + 1] = spec.name end
    return names
end
return M
