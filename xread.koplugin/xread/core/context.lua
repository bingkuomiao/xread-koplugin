-- xread.koplugin/xread/core/context.lua
-- 会话上下文统一入口：只委托 SHARED.runtime / SHARED.session 的显式方法，不再直接写未登记字段。
local Safe = require("xread.core.err").scope("context")
local UIManager = require("ui/uimanager")
local M = {}
local shared_ref
function M.setup(shared)
    shared_ref = shared
end
local function S() return shared_ref or {} end
local function runtime() return S().runtime end
local function session() return S().session end
function M.set_ui(ui, source)
    local rt = runtime()
    if rt and rt.set_ui then rt:set_ui(ui, source); return true end
    return false
end
function M.ui()
    local rt = runtime()
    return rt and rt:get("ui") or nil
end
--- 生产代码不再各自读 owner.ui，而是先取当前登记的会话；只有尚未登记
--- （插件刚 init、测试替身）时才退回实例自身的 ui。
function M.current(owner)
    local ui = M.ui()
    if ui ~= nil then return ui end
    return owner and owner.ui or nil
end
--- 清空当前 ui，但只在调用方确实是「当前登记的那个」时才清。
function M.clear_ui(ui)
    local rt = runtime()
    if rt and rt.clear_ui then return rt:clear_ui(ui) end
    return false
end
function M.in_stack(ui)
    local stack = UIManager._window_stack
    if type(stack) ~= "table" or #stack == 0 then return true end
    for i = #stack, 1, -1 do
        if stack[i] and stack[i].widget == ui then return true end
    end
    return false
end
--- 能直接 switchDocument 的实例：有 document，且还在窗口栈里。
function M.reader()
    local ui = M.ui()
    if ui and ui.document and M.in_stack(ui) then return ui end
    local ok, ReaderUI = Safe.probe(require, "apps/reader/readerui")
    local inst = ok and ReaderUI and ReaderUI.instance
    if inst and inst.document and M.in_stack(inst) then return inst end
    return nil
end
function M.book()
    local s = session()
    return s and s:get("book") or nil
end
function M.index()
    local s = session()
    return tonumber(s and s:get("index")) or nil
end
function M.set_session(book, index)
    local s = session()
    if s and s.bind then s:bind(book, index) end
end
function M.clear_session()
    local s = session()
    if s and s.clear_context then s:clear_context() end
end
function M.describe()
    local rt, s = runtime(), session()
    local ui = rt and rt:get("ui")
    local book = s and s:get("book")
    return string.format("ui=%s source=%s in_stack=%s book=%s chap=%s",
        tostring(ui), tostring(rt and rt:get("ui_source") or "-"), tostring(ui and M.in_stack(ui) or false),
        tostring(book and (book.name or book.bookUrl) or "-"), tostring(s and s:get("index") or "-"))
end
return M