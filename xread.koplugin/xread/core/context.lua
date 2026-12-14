-- xread.koplugin/xread/core/context.lua
-- 会话上下文（A2 第一批，0.6.198）。
--
-- 问题：插件在 FileManager 和 ReaderUI 里各有一个实例，两个实例都往 SHARED.ui 写
-- 「当前 ui」，但 `self.ui` 又各自保留一份。doOpen 里要判断「谁是能 switchDocument 的
-- 阅读器」时只能靠 `SHARED.ui` + 窗口栈临时猜，出现过 reuse=false 的歧义。
--
-- 这里把「当前会话」收敛到一个对象：
--   Context.set_ui(ui)   唯一写入点（同时镜像到 SHARED.ui，旧调用点不用改）
--   Context.ui()         当前登记的 ui
--   Context.reader()     能真正 switchDocument 的 ReaderUI（有 document 且在窗口栈里）
--   Context.in_stack(ui) 是否还挂在 UIManager._window_stack 上
--   Context.book()/index()  会话书与章号（读写 SHARED，保持一份数据）
--
-- 约定：只做「读一致 + 写单点」，不做生命周期；ui 的销毁仍由 KOReader 负责。

local Safe = require("xread.core.err").scope("context")
local UIManager = require("ui/uimanager")

local M = {}

local shared_ref

function M.setup(shared)
    shared_ref = shared
end

local function S() return shared_ref or {} end

function M.set_ui(ui, source)
    local s = S()
    if ui then
        s.ui = ui
        s.ui_source = tostring(source or "?")
        s.ui_at = os.time()
    elseif s.ui ~= nil then
        s.ui = nil
        s.ui_source = nil
        s.ui_at = nil
    end
end

function M.ui()
    return S().ui
end

--- A2（0.6.210）：统一读取入口。
--- 生产代码不再各自读 owner.ui，而是先取当前登记的会话；只有尚未登记
--- （插件刚 init、测试替身）时才退回实例自身的 ui。
--- owner 只在兜底时使用，正常路径不会访问它，避免把已拆实例的旧 ui 当当前会话。
function M.current(owner)
    local ui = S().ui
    if ui ~= nil then return ui end
    return owner and owner.ui or nil
end

--- 清空当前 ui，但只在调用方确实是「当前登记的那个」时才清，
--- 避免 FileManager 实例晚一步的 cleanup 把 ReaderUI 登记的会话清掉。
function M.clear_ui(ui)
    local s = S()
    if ui == nil or s.ui == ui then
        s.ui = nil
        s.ui_source = nil
        s.ui_at = nil
        return true
    end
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
--- 优先当前登记的 ui（ReaderUI 自己发起的跳章），否则退回 ReaderUI.instance。
function M.reader()
    local ui = S().ui
    if ui and ui.document and M.in_stack(ui) then return ui end
    local ok, ReaderUI = Safe.probe(require, "apps/reader/readerui")
    local inst = ok and ReaderUI and ReaderUI.instance
    if inst and inst.document and M.in_stack(inst) then return inst end
    return nil
end

function M.book() return S().book end
function M.index() return tonumber(S().index) or nil end

function M.set_session(book, index)
    local s = S()
    s.book = book
    s.index = tonumber(index) or nil
end

function M.clear_session()
    local s = S()
    s.book, s.index = nil, nil
end

function M.describe()
    local s = S()
    local ui = s.ui
    return string.format("ui=%s source=%s in_stack=%s book=%s chap=%s",
        tostring(ui), tostring(s.ui_source or "-"), tostring(ui and M.in_stack(ui) or false),
        tostring(s.book and (s.book.name or s.book.bookUrl) or "-"), tostring(s.index or "-"))
end

return M
