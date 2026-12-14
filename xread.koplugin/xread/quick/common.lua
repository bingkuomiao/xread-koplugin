-- xread/quick/common.lua —— 快捷面板各 install 段共用的守卫、日志与页号助手。
-- 0.6.283：从 feature_quick_actions.lua 头部抽出，避免各 install 模块各复制一份。

local Context = require("xread.core.context")

local Err = require("xread.core.err")
local M = {}

-- 0.6.230：把散落的裸 pcall 收成可回查错误号的守卫（立即执行，语义与 pcall 一致）
local function guard(fn, ...)
    return Err.safe("ui", "quick.guard", nil, fn, ...)
end

-- 0.6.177：文件末尾的 ReaderFooter 生成器是模块级闭包（没有 self）， 需要写诊断日志时统一走这里，用 SHARED.plugin 找到当前插件实例。
-- 实例没就绪（ReaderUI 初始化早期）就静默跳过，绝不在页脚生成里抛错。
local function xlog(level, tag, fmt, ...)
    local plugin = require("xread.core.shared").plugin
    if not (plugin and type(plugin._logWrite) == "function") then return end
    -- Lua 5.1：嵌套函数里不能直接用 ...，先打包成表再展开
    local n = select("#", ...)
    local args = { ... }
    Err.safe("misc", "quick.panel.init", nil, function()
        plugin:_logWrite(level, tag, fmt, unpack(args, 1, n))
    end)
end

    -- 0.6.229：当前这一话到底有多少页。服务端布局里的 in_pages 会过期 （真机第22话布局说 9 页、CBZ 里其实是 10 页），于是最后两页都显示「9 / 9」，
    -- 而且真正的末页要点两下才跨章。单话一包时以包内页数为准。
local function comicDocPages(env, index, ui)
    local SHARED = env.SHARED
        -- 注意：SHARED.ui 在插件里从来没有被赋值（一直是 nil）， 所以这里必须由调用方把 footer.ui / pager.ui 传进来， 否则整段判据永远返回 nil
        -- —— 0.6.229 第一版就是这么「没生效」的。
        ui = ui or (SHARED.plugin and Context.current(SHARED.plugin))
        local d = ui and ui.document
        if not (d and d.getPageCount) then return nil end
        local n = tonumber(d:getPageCount())
        local first = tonumber(SHARED.doc_first) or index
        local last = tonumber(SHARED.doc_last) or index
        if n and n > 0 and first == last and (not index or first == index) then
            return n
        end
        return nil
    end

-- 0.6.269：漫画页号取法。CBZ 打开时 ui.document 常为 nil（异步换文档/图片会话），
-- getCurrentPage 回落 nil，「读到一半预取相邻话」就会从入口断掉。漫画页号与包内页号
-- 一一对应，取不到文档页码时用插件自己记的页脚页码兜底。
local function prefetchPageNo(ui, SHARED)
    local doc = ui and ui.document
    local p = doc and doc.getCurrentPage and doc:getCurrentPage()
    if p then return tonumber(p) end
    if SHARED.is_comic or type(SHARED.comic_layout) == "table" then
        local ft = ui and ui.view and ui.view.footer
        return tonumber(ft and ft.pageno)
    end
    return nil
end

M.guard = guard
M.xlog = xlog
M.comicDocPages = comicDocPages
M.prefetchPageNo = prefetchPageNo

return M
