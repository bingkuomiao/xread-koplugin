-- xread.koplugin/xread/feature/feature_font.lua
--
-- 为什么插件要自己记字号：书按「每批一章/几章」拼成独立 html，KOReader 的 cre 字号
-- 是**按文档**存在各自 sidecar（cre_font_size）里的。于是在正文设置里把 22 改成 20
-- 只对当前这一章生效；翻回之前打开过的章节时，那个 html 的 sidecar 还是 22，
-- 字体就"变回去"——真机反馈的「字体调整没有全部生效」。
-- 做法：字号由插件持有（font_size 设置项），每个新文档就绪时对齐一次。
-- 只作用于通过阅读X打开的书，不影响用户用 KOReader 直接看本地书的字号。
local Safe = require("xread.core.err").scope("featurefont")
local Screen = require("device").screen
local Plog = require("xread.core.plog")
local Event = require("ui/event")
local Timer = require("xread.core.timer")
local M = {}
-- 0.7.70：默认正文字号由 25 调整为 23（用户要求；已有 font_size 设置的用户不受影响）。
local FONT_SIZE_DEFAULT = 23
function M.setup(env)
    local SHARED, api = env.SHARED, {}
    SHARED.services.font = api
    function api.fontSizePref(self)
        local v = tonumber(SHARED.services.settings_log.getSetting(self, "font_size", tostring(FONT_SIZE_DEFAULT)))
        if not v then v = FONT_SIZE_DEFAULT end
        if v < 12 then v = 12 end
        if v > 255 then v = 255 end
        return v
    end
    --- 记住用户刚选的字号（正文设置「字号」/ 快捷面板 ± 都走这里）
    function api.rememberFontSize(self, size)
        local v = tonumber(size)
        if not v then return end
        if v < 12 then v = 12 end
        if v > 255 then v = 255 end
        if math.abs(v - api.fontSizePref(self)) < 0.01 then return end
        SHARED.services.settings_log.saveSetting(self, "font_size", tostring(v))
        Plog.dlog("font_pref", "set size=%s", tostring(v))
    end
    --- 把插件记住的字号应用到当前文档（不等价于 KOReader 原生菜单里的改字号）
    --- onReaderReady 里立刻 setFontSize，若文档还在 reflow，这次设置会被随后的
    --- 首次排版覆盖（真机表现：偶尔某章字号没对齐，往前翻才恢复）。这里先等
    --- 页面数 > 0（reflow 有结果）再应用；最多重试 ~3s，避免死循环。
    function api.fontFacePref(self)
        local v = tostring(SHARED.services.settings_log.getSetting(self, "font_face", "") or "")
        if v == "system" then v = "" end
        return v
    end
    function api.defaultFontFace()
        local ok, face = Safe.probe(function()
            local cre = require("document/credocument"):engineInit()
            return cre and cre.default_font
        end)
        if ok and type(face) == "string" and face ~= "" then return face end
        return "Noto Serif"
    end
    function api.rememberFontFace(self, face)
        face = tostring(face or "")
        if face == "system" then face = "" end
        if face == api.fontFacePref(self) then return end
        SHARED.services.settings_log.saveSetting(self, "font_face", face)
        Plog.dlog("font_pref", "set face=%s", face == "" and "system" or face)
    end
    function api.applyFontFacePref(self, override)
        local ui = self and self.ui
        if not (ui and ui.document and ui.font) then return false end
        local want = override
        if want == nil then want = api.fontFacePref(self) end
        if want == "" or want == "system" then want = api.defaultFontFace() end
        local cur = nil
        Safe.safe(function() cur = ui.font.font_face end)
        if cur == want then return false end
        local ok = Safe.safe(function()
            ui.font.font_face = want
            ui.document:setFontFace(want)
            Safe.safe(function()
                if ui.doc_settings then ui.doc_settings:saveSetting("font_face", want) end
            end)
            Timer.fire("font", 0.15, function()
                if self.ui ~= ui then return end
                Safe.safe(function() ui:handleEvent(Event:new("UpdatePos")) end)
            end, Timer.book_scope())
        end)
        Plog.dlog("font_pref", "apply face=%s cur=%s ok=%s", tostring(want), tostring(cur), tostring(ok))
        return ok
    end
    function api.applyFontSizePref(self)
        local ui = self.ui
        if not (ui and ui.document and ui.font) then return false end
        local pages = 0
        Safe.safe(function() pages = tonumber(ui.document:getPageCount()) or 0 end)
        if pages <= 0 then
            local tries = (self._font_wait_tries or 0) + 1
            if tries > 15 then
                self._font_wait_tries = nil
                Plog.dlogw("font_pref", "wait_timeout pages=0")
                return false
            end
            self._font_wait_tries = tries
            Timer.fire("font", 0.2, function()
                -- 文档可能已经被关掉/换掉，只在同一个 ui 上重试
                if self.ui == ui then api.applyFontSizePref(self) end
            end, Timer.book_scope())
            return false
        end
        self._font_wait_tries = nil
        local want = api.fontSizePref(self)
        local cur = nil
        Safe.safe(function() cur = tonumber(ui.font.configurable and ui.font.configurable.font_size) end)
        if cur and math.abs(cur - want) < 0.01 then return false end
        local ok = Safe.safe(function()
            if ui.font.configurable then ui.font.configurable.font_size = want end
            ui.document:setFontSize(Screen:scaleBySize(want))
            -- 顺手写进本文件的 sidecar：下次打开这个 html 时 KOReader 读到的就是新号数，
            -- 不会出现「先按旧号排版、再被我们纠正」的一次多余重排。
            Safe.safe(function()
                if ui.doc_settings then
                    ui.doc_settings:saveSetting("cre_font_size", want)
                end
            end)
            -- setFontSize 会触发异步 reflow；等它落定再 UpdatePos，
            -- 否则按旧版式算出的页位置会把阅读位置带偏。
            Timer.fire("font", 0.15, function()
                if self.ui ~= ui then return end
                Safe.safe(function() ui:handleEvent(Event:new("UpdatePos")) end)
            end, Timer.book_scope())
        end)
        Plog.dlog("font_pref", "apply want=%s cur=%s ok=%s", tostring(want),
            tostring(cur), tostring(ok))
        return ok
    end
end
return M
