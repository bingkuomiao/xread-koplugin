-- xread/reader/reader_night.lua — 0.6.256：夜间模式成组下沉（书内夜晚 + 全局反色 + 页脚翻色）
--
-- 原为 feature_quick_actions 里的 7 个 XRead 方法 + 1 个文件级 local。它们只需要
-- Context / Autotest / Repaint / DeviceListener / Screen 与全局设置，不需要为了工作
-- 而持有整个 XRead；下沉后按「模块函数 + self」调用，方法数 -7。
local Context = require("xread.core.context")
local Autotest = require("xread.core.autotest")
local Repaint = require("xread.uikit.repaint")
local UIManager = require("ui/uimanager")
local Screen = require("device").screen
local Err = require("xread.core.err")
local Footer = require("xread.reader.reader_footer")
local SHARED = require("xread.core.shared")
local M = {}
local guard = Err.scope("ui", "night.guard").safe
-- 0.6.265（#6）：书级夜间原来只写 per-document 的 doc_settings，切章换了 TXT 就
-- 读不到，回落全局 —— 夜里切一章变回白天。补一份按书索引的插件级存档。
local BOOK_NIGHT_MAP = "xread_book_night_map"
local BOOK_NIGHT_MAX = 50
-- 0.7.87：首页「夜晚」是全局开关，必须在切换后压过所有既有书级覆盖。
-- 每次全局切换递增 epoch，书级覆盖只在自己记录时的 epoch 仍等于当前值时生效；
-- 这样不用逐本翻找并清理历史 doc_settings 边车也能让已读书籍全部跟随全局。
local GLOBAL_NIGHT_EPOCH = "xread_global_night_epoch"
local function globalEpoch()
    local n = 0
    guard(function()
        local v = G_reader_settings and G_reader_settings:readSetting(GLOBAL_NIGHT_EPOCH)
        if type(v) == "number" and v >= 0 then n = v end
    end)
    return n
end
local function nightKey(self)
    local b = SHARED and SHARED.session:get("book")
    local k = b and (b.bookUrl or b.name) or nil
    if k and k ~= "" then return tostring(k) end
    local ui = Context.current(self)
    local f = ui and ui.document and ui.document.file
    if f and f ~= "" then return "file:" .. tostring(f) end
    return nil
end
local function mapGet(key)
    if not key then return nil, nil end
    local tbl
    guard(function() tbl = G_reader_settings:readSetting(BOOK_NIGHT_MAP) end)
    if type(tbl) ~= "table" then return nil, nil end
    local v = tbl[key]
    if type(v) == "boolean" then return v, 0 end
    if type(v) == "table" and type(v.on) == "boolean" then
        local e = type(v.epoch) == "number" and v.epoch or 0
        return v.on, e
    end
    return nil, nil
end
local function mapSet(key, on)
    if not key then return end
    guard(function()
        local tbl = G_reader_settings:readSetting(BOOK_NIGHT_MAP)
        if type(tbl) ~= "table" then tbl = {} end
        tbl[key] = { on = on and true or false, epoch = globalEpoch() }
        -- 只留最近 BOOK_NIGHT_MAX 本，避免设置文件无限长大
        local keys = {}
        for k in pairs(tbl) do keys[#keys + 1] = k end
        if #keys > BOOK_NIGHT_MAX then
            table.sort(keys)
            for i = 1, #keys - BOOK_NIGHT_MAX do tbl[keys[i]] = nil end
        end
        G_reader_settings:saveSetting(BOOK_NIGHT_MAP, tbl)
        G_reader_settings:flush()
    end)
end
--- 全局夜晚是否开启：只看屏幕当前的视觉状态，不看设置值。
--- （按设置比对比会把「切回日间」当成已到位而跳过，表现为点了没反应。）
function M.globalNightOn()
    local on = false
    guard(function() on = (Screen and Screen.night_mode) and true or false end)
    return on
end
--- 当前这本书是否处于「视觉夜晚」：没单独设过（或设置早于最近一次全局切换）时跟随全局。
function M.bookNightOn(self)
    local ui = Context.current(self)
    if not ui then return M.globalNightOn() end
    local epoch_now = globalEpoch()
    local ds = ui.doc_settings
    local v, e = nil, nil
    if ds then
        guard(function()
            v = ds:readSetting("xread_book_night")
            e = ds:readSetting("xread_book_night_epoch")
        end)
    end
    if type(v) == "boolean" then
        if type(e) ~= "number" then e = 0 end
        if e == epoch_now then return v end
    end
    local mv, me = mapGet(nightKey(self))
    if type(mv) == "boolean" and me == epoch_now then return mv end
    return M.globalNightOn()
end
--- 正文局部夜晚的源色是否需要写成深色：
--- 全局夜晚靠整屏反色实现，源色只有在「书本地夜晚 ≠ 全局夜晚」时才该写深色。
function M.visualNightOn(self) return M.globalNightOn() or M.bookNightOn(self) end
function M.bookNightSourceDark(self)
    return M.bookNightOn(self) ~= M.globalNightOn()
end
function M.bookNightCss(self)
    if not M.bookNightSourceDark(self) then return "" end
    return [[
    html, body { background-color: #000000 !important; color: #F2F2F2 !important; }
    body, body * { color: #F2F2F2 !important; border-color: #555555 !important; }
    a, a * { color: #F2F2F2 !important; }
    ]]
end
--- 页脚翻色：正文黑、页脚白这种半截反色，按源色把页脚底色/文字一起翻过来。
function M.applyReaderChromeNight(self)
    local ui = Context.current(self)
    if not ui then return end
    local footer = ui.view and ui.view.footer
    if not footer then return end
    local dark = M.bookNightSourceDark(self)
    local Blitbuffer = require("ffi/blitbuffer")
    guard(function()
        -- 页脚容器会被 updateFooterContainer 按白底重建，所以先重建再改色
        if footer.updateFooterContainer then footer:updateFooterContainer() end
        if footer.footer_content then
            footer.footer_content.background =
                dark and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE
        end
        if footer.footer_text then
            footer.footer_text.fgcolor =
                dark and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK
        end
        if footer.resetLayout then footer:resetLayout(true) end
        Footer.footerUpdate(self, true)   -- 0.6.129：统一出口，换文档窗口内只更新文本
    end)
    if Autotest.enabled() then
        Autotest.log("chrome_night dark=" .. tostring(dark))
    end
end
--- 0.8.91：漫画（CBZ/mupdf）走全局反色时，文档自身必须预反色一次，否则整页图片会被
--- 夜间反色翻成负片（真机反馈：首页开夜间后漫画图片也反色）。KOReader 的
--- kopt_nightmode_document 正是为此设计：nightmode_document=1 时 mupdf 在夜间先把
--- 页面反色绘制，随后屏幕级反色再翻回来，图片保持原色。仅对 .cbz 生效，不影响正文。
function M.applyComicNightMode(self)
    local ui = Context.current(self)
    local doc = ui and ui.document
    if not (doc and doc.configurable) then return false end
    local file = tostring(doc.file or ""):lower()
    if file:sub(-4) ~= ".cbz" then return false end
    local target = M.globalNightOn() and 1 or 0
    if doc.configurable.nightmode_document ~= target then
        doc.configurable.nightmode_document = target
        guard(function()
            if doc.resetCallCache then doc:resetCallCache() end
        end)
    end
    if Autotest.enabled() then
        Autotest.log("comic_night_document=" .. tostring(target))
    end
    return true
end
function M.applyBookNightCss(self)
    local ui = Context.current(self)
    if not (ui and ui.document) then
        if Repaint and type(Repaint.set_book_night_dark) == "function" then
            Repaint.set_book_night_dark(false)
        end
        return
    end
    M.applyComicNightMode(self)
    local dark = M.bookNightSourceDark(self)
    if Repaint and type(Repaint.set_book_night_dark) == "function" then
        Repaint.set_book_night_dark(dark)
    end
    guard(function()
        if ui.document.setBackgroundColor then
            -- 0.6.260：cre 的 setBackgroundColor 只吃 0xRRGGBB 数字，原来直接把
            -- "#000000" 和设置里的字符串塞进去，切夜间必报 EU0001。
            local raw = dark and "#000000"
                or (G_reader_settings and G_reader_settings:readSetting("cre_background_color"))
            local col
            if type(raw) == "number" then
                col = raw
            elseif type(raw) == "string" then
                local hex = raw:gsub("^#", "")
                if #hex == 6 or #hex == 8 then col = tonumber(hex, 16) end
            end
            -- 0.6.270（#2 真凶）：切回日间时 cre_background_color 通常没设过，raw 是 nil，
            -- col 也就是 nil —— 于是「恢复白色」这一步被整个跳过，正文底色还停在上一次的
            -- 全黑上；同时深色 CSS 已经撤掉、字色回到黑色，黑底黑字就是用户看到的整页黑。
            -- 没有显式设置时一律按白底恢复。
            if not col then col = dark and 0x000000 or 0xFFFFFF end
            ui.document:setBackgroundColor(col)
            -- 0.6.268（#2）：只改属性不清调用缓存，CRe 还按旧底色出页，
            -- 切夜晚时会先整页黑/整页白再补字。
            if ui.document.resetCallCache then ui.document:resetCallCache() end
        end
    end)
    guard(function() SHARED.services.book_settings.applyParaIndent(self) end)
    -- 正文换色后页脚也要跟着换，否则夜里正文黑、页脚一条白
    M.applyReaderChromeNight(self)
end
function M.toggleNightMode(self, opts)
    local target = not M.globalNightOn()
    -- 0.6.268（#2）：不再调用 DeviceListener:onToggleNightMode()。
    -- 它内部自己 UIManager:setDirty("all", "full")，我们随后还要再刷一次整屏，
    -- 两次全刷连着走，就是用户看到的「先黑一下、再白一下」。这里按同样的步骤自己做，
    -- 只在最后统一刷一次。
    guard(function() Screen.toggleNightMode(Screen) end)
    guard(function()
        local ui = Context.current(self)
        local doc = ui and ui.document
        if doc and doc.provider == "crengine" then
            -- CRe 的调用缓存不清，反色后仍按旧色画页
            doc:resetCallCache()
            if ui.highlight then ui.highlight:setSelectionColor() end
        end
    end)
    guard(function()
        if G_reader_settings then
            G_reader_settings:saveSetting("night_mode", target)
            -- 全局切换：epoch 前进一代并清空插件级书级地图，所有书（含边车里
            -- 还存着旧覆盖的）统一跟随本次全局明暗。
            G_reader_settings:saveSetting(GLOBAL_NIGHT_EPOCH, globalEpoch() + 1)
            G_reader_settings:saveSetting(BOOK_NIGHT_MAP, {})
            G_reader_settings:flush()
        end
    end)
    -- 广播给其它监听者（前置光等），但它们不能再触发一次整屏刷新
    guard(function() UIManager:ToggleNightMode(target) end)
    -- 全局反色后，正文局部夜晚的源色要跟着重算一次。
    M.applyBookNightCss(self)
    if not (opts and opts.defer_commit) then Repaint.commit() end
    if Autotest.enabled() then
        Autotest.log("global_night=" .. tostring(M.globalNightOn())
            .. " book_night=" .. tostring(M.bookNightOn(self))
            .. " epoch=" .. tostring(globalEpoch()))
    end
end
--- 正文菜单/工具栏的「夜晚」：只切当前书籍的明暗，菜单和弹出页保持原样。
function M.toggleBookNightMode(self)
    local ui = Context.current(self)
    if not (ui and ui.doc_settings) then return end
    local on = not M.bookNightOn(self)
    local epoch_now = globalEpoch()
    guard(function()
        ui.doc_settings:saveSetting("xread_book_night", on)
        ui.doc_settings:saveSetting("xread_book_night_epoch", epoch_now)
        ui.doc_settings:flush()
    end)
    mapSet(nightKey(self), on)
    M.applyBookNightCss(self)
    -- 书级夜晚切换与全局夜晚一样走 GC16 非闪，不再用白天 full 先黑后白。
    if Repaint and type(Repaint.begin_quiet_gc16) == "function" then
        Repaint.begin_quiet_gc16()
    end
    Repaint.commit()
    if Repaint and type(Repaint.end_quiet_gc16) == "function" then
        Repaint.end_quiet_gc16(2)
    end
    if Autotest.enabled() then
        Autotest.log("book_night=" .. tostring(on)
            .. " global_night=" .. tostring(M.globalNightOn())
            .. " epoch=" .. tostring(epoch_now))
    end
end
return M
