-- xread/reader/comic_plate.lua 0.6.233：漫画跨话加载时段的全屏加载牌。
--
-- 起的「冻结重绘」设计：换文档期间故意让屏幕保持旧正文，等新阅读器 show 完再整屏重画一帧 —— 换话只花 200ms 时看不出，一旦要下包（几秒到几十秒），
-- 旧话就一直停在屏上，读起来就是「先闪一下 95 话再跳 87 话」。
--
-- 本地已缓存的目标话仍然走冻结（快，且没有错误内容）；只有「必须下载」的 跨话切换才在动手下载前先把整屏换成这张加载牌： · 屏幕上不再有旧话内容，用户看到的第一个画面就是「正在加载第 87
-- 话」； · 牌本身是静态的，e-ink 只需一次整屏刷新； · 新文档真正画出来后由调用方关闭（与正文那一帧合并成一次刷新）。
--
-- 单实例 + 看门狗：任何异常路径（下载失败、用户离开、回调没走到）都不能把 这张白牌永久留在屏幕上。
local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font")
local Screen = require("device").screen
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local Timer = require("xread.core.timer")
local Widget = require("ui/widget/widget")
-- 0.6.271（#2）：加载牌要接手势，必须继承 InputContainer（纯 Widget 不处理 ges_events）
local InputContainer = require("ui/widget/container/inputcontainer")
local Autotest = require("xread.core.autotest")
local Err = require("xread.core.err")
local Repaint = require("xread.uikit.repaint")
local GestureRange = require("ui/gesturerange")
local _ = require("gettext")
local M = {}
local live = nil
local live_key = nil
local live_gen = nil
-- 看门狗时长：漫画单话下载预算默认 30s（comic_open_budget），再留 10s 余量。
local WATCHDOG_SECS = 40
-- 裸 pcall 收成可回查错误号的守卫（lint 棘轮不允许新增裸 pcall）。
local guard = Err.scope("ui", "comic_plate.op").safe
local function night_ui()
    local ok, v = guard(function() return Repaint.night_eink() end)
    return ok and v == true
end
local Plate = InputContainer:extend{ _xread_owned = true }
function Plate:init()
    self.dimen = Screen:getSize()
    self.face_title = Font:getFace("cfont", 26)
    self.face_sub = Font:getFace("cfont", 18)
    self.face_hint = Font:getFace("cfont", 14)
    self.title = TextWidget:new{
        text = self.title_text or "", face = self.face_title, bold = true,
    }
    self.sub = TextWidget:new{
        text = self.sub_text or "", face = self.face_sub,
    }
    self.hint = TextWidget:new{
        text = self.hint_text or _("正在下载本话图片，请稍候"), face = self.face_hint,
        max_width = self.dimen.w - Screen:scaleBySize(48),
    }
    -- 0.6.271（#2）：加载牌是整屏纯 Widget，以前没有任何手势，点中间什么都没发生，
    -- 用户在下包等待的十几秒里既呼不出工具栏也没法回书架。这里补一个整屏 Tap。
    self.ges_events = {
        Tap = { GestureRange:new{ ges = "tap", range = self.dimen } },
    }
    self.gap = Screen:scaleBySize(18)
    local ts, ss, hs = self.title:getSize(), self.sub:getSize(), self.hint:getSize()
    self.ch_h = ts.h + ((self.sub_text or "") ~= "" and (self.gap + ss.h) or 0)
        + self.gap + hs.h
end
function Plate:onTap()
    -- 只转交一次点击，牌本身不关（下载还没结束）；工具栏由调用方弹在牌上面。
    local cb = self.on_tap
    if cb then guard(cb) end
    return true
end
function Plate:paintTo(bb, x, y)
    -- 整屏白底：这一步就是「抹掉上一话画面」，比在半透明卡上压暗更彻底。
    bb:paintRect(x, y, self.dimen.w, self.dimen.h, Blitbuffer.COLOR_WHITE)
    local ts, ss, hs = self.title:getSize(), self.sub:getSize(), self.hint:getSize()
    local cx = x + math.floor(self.dimen.w / 2)
    local top = y + math.floor((self.dimen.h - self.ch_h) / 2)
    self.title:paintTo(bb, cx - math.floor(ts.w / 2), top)
    local cursor = top + ts.h
    if (self.sub_text or "") ~= "" then
        cursor = cursor + self.gap
        self.sub:paintTo(bb, cx - math.floor(ss.w / 2), cursor)
        cursor = cursor + ss.h
    end
    cursor = cursor + self.gap
    self.hint:paintTo(bb, cx - math.floor(hs.w / 2), cursor)
end
--- 显示加载牌。重复调用同 key 不重建（原地保留，避免白牌闪两下）。
--- @param opts table { key=string, title=string, sub=string, hint=string }
function M.show(opts)
    opts = type(opts) == "table" and opts or {}
    local key = tostring(opts.key or "comic")
    if live and live_key == key then return live end
    M.close()
    local ok, w = guard(function()
        return Plate:new{
            title_text = tostring(opts.title or _("正在加载")),
            sub_text = tostring(opts.sub or ""),
            hint_text = tostring(opts.hint or _("正在下载本话图片，请稍候")),
            on_tap = opts.on_tap,
        }
    end)
    if not ok or not w then return nil end
    live, live_key = w, key
    -- "full"：整屏重画，确保旧话像素被真正覆盖，不留 e-ink 残影。
    -- 0.8.93：夜间墨水屏不走 full（PW3 夜间 full 会整屏白闪），改用非闪烁模式。
    -- 0.8.94：夜间改走 ui，经 repaint 包装为 GC16 PARTIAL 高保真非闪烁局刷（不再用 fast/DU）。
    guard(function()
        if night_ui() then
            UIManager:show(w, "ui")
        else
            UIManager:show(w, "full")
            Repaint.commit()
        end
    end)
    if Autotest.enabled() then
        Autotest.logf("comic_plate show key=%s title=%s", key, tostring(opts.title or ""))
    end
    -- 看门狗：任何路径没关掉它，到点自己收，绝不让用户卡在白屏上。
    local my_gen = {}
    live_gen = my_gen
    Timer.after("comic_plate.watchdog", WATCHDOG_SECS, function()
        if live_gen ~= my_gen then return end
        if Autotest.enabled() then Autotest.logf("comic_plate watchdog key=%s", key) end
        M.close()
    end, Timer.book_scope())
    return w
end
--- 关闭加载牌（整屏刷，与随后的正文帧合并成一次）。
function M.close(reason)
    Timer.cancel("comic_plate.watchdog")
    if not live then return false end
    local w = live
    live, live_key = nil, nil
    live_gen = nil
    guard(function()
        if night_ui() then
            Repaint.close(w, "ui")
        else
            Repaint.close(w)
        end
    end)
    if Autotest.enabled() then
        Autotest.logf("comic_plate close reason=%s", tostring(reason or ""))
    end
    return true
end
--- 换掉牌上的提示行（0.6.273 #2：牌上点一下、阅读器还没起来时给个明确回执）
function M.set_hint(text)
    if not live then return false end
    local s = tostring(text or "")
    if s == "" then return false end
    if live.hint_text == s then return true end
    guard(function()
        live.hint_text = s
        live.hint:setText(s)
        -- ch_h 是 init 时算好的一整块高度，换字后必须重算，否则 paintTo 会按旧高度排
        local ts, ss, hs = live.title:getSize(), live.sub:getSize(), live.hint:getSize()
        live.ch_h = ts.h + ((live.sub_text or "") ~= "" and (live.gap + ss.h) or 0)
            + live.gap + hs.h
        -- 整屏牌，走统一刷新入口（lint 不允许裸 setDirty "full"）；夜间走 ui 避免白闪与残影。
        if night_ui() then Repaint.setDirty(live, "ui") else Repaint.commit() end
    end)
    return true
end
function M.is_active()
    return live ~= nil
end
--- 换掉牌上的标题行（0.7.14）：开书时云端进度更靠后会把实际起话改掉，
--- 而牌是点下去那一刻按本地旧话名上的屏（真机看到「牌上写第 354 话 1，
--- 读出来的却是云端更新的那一话」）。只换文字并重排高度，不重建控件、
--- 不重新上屏，避免白牌闪两下。
function M.set_title(text)
    if not live then return false end
    local s = tostring(text or "")
    if s == "" then return false end
    if live.title_text == s then return true end
    guard(function()
        live.title_text = s
        live.title:setText(s)
        -- ch_h 是 init 时算好的一整块高度，换字后必须重算，否则 paintTo 会按旧宽度/旧高度排
        local ts, ss, hs = live.title:getSize(), live.sub:getSize(), live.hint:getSize()
        live.ch_h = ts.h + ((live.sub_text or "") ~= "" and (live.gap + ss.h) or 0)
            + live.gap + hs.h
        if night_ui() then Repaint.setDirty(live, "ui") else Repaint.commit() end
    end)
    return true
end
return M
