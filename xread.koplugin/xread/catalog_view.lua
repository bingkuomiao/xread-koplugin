local Safe = require("xread.err").scope("catalogview")
local LocalUtil = require("xread.core.local_util")
local Layout = require("xread.ui.layout")   -- 0.6.232：布局统一实现
-- xread.koplugin/xread/catalog_view.lua

-- 自绘目录页：左侧书籍信息，右侧章节列表，底部分页。

local Autotest = require("xread.autotest")
local Timer = require("xread.core.timer")
local Blitbuffer    = require("ffi/blitbuffer")

local Geom          = require("ui/geometry")

local Font          = require("ui/font")


local Device        = require("device")

local GestureRange  = require("ui/gesturerange")

local UIManager     = require("ui/uimanager")

local ImageWidget   = require("ui/widget/imagewidget")
local Perf          = require("xread.perf")

local TextWidget    = require("ui/widget/textwidget")

-- 补 TextWidget 缺失的静态宽度测量（见 text_metrics.lua）
require("xread.text_metrics")

local FrameContainer = require("ui/widget/container/framecontainer")

local CenterContainer = require("ui/widget/container/centercontainer")

local VerticalGroup = require("ui/widget/verticalgroup")

local HorizontalGroup = require("ui/widget/horizontalgroup")

local HorizontalSpan = require("ui/widget/horizontalspan")

local VerticalSpan  = require("ui/widget/verticalspan")

local LineWidget    = require("ui/widget/linewidget")

local Button        = require("ui/widget/button")

local InputContainer = require("ui/widget/container/inputcontainer")

local Widget        = require("ui/widget/widget")

local FocusManager  = require("ui/widget/focusmanager")

local util          = require("util")

local _             = require("gettext")

local T             = require("ffi/util").template
local UiKit = require("xread.miui.ui_kit")
local Repaint = require("xread.miui.repaint")
local CatalogView = FocusManager:extend{
    -- 0.6.116：目录是整屏覆盖层。设 covers_fullscreen 让 UIManager 重绘时跳过它
    -- 下面的 ReaderUI（含底栏 footer），消除「点目录后底部残留章节名/页码」的残影。
    covers_fullscreen = true,

    book = nil,

    chapters = nil,

    cover_path = nil,

    page = 1,

    dur_index = nil,

    back_label = nil,

    on_select = nil,

    on_back = nil,

    order = "asc",           -- "asc" 正序 / "desc" 倒序
    on_order_toggle = nil,    -- function(next_order) 点倒序/正序按钮时切顺序

    selected_index = nil,     -- 刚点选、正在跳转的章节（1 基，chapters 真实下标）

    on_page_changed = nil,

    cache_fn = nil,          -- function(chapter_index) → "active" | "cached" | nil

    on_cache_changed = nil,  -- function(page) 状态变化时重建页面

}

local scaled = UiKit.scaled

-- 透明无底黑字按钮（v0.6.43 按用户要求从黑底白字改回）。 KOReader 的 Button 即使 background=nil 也会给 frame 填白底，必须在 init
-- 之后把 frame.background / color / bordersize 全部清掉才是真透明。 文字色默认黑，但 enableDisable 会把禁用态改成深灰；这里覆盖为始终黑字
-- （禁用态只关回调，不改颜色），避免四个按钮里有两个看着发灰。
local function flat_button(opts)
    opts.background = nil
    opts.bordersize = 0
    local b = Button:new(opts)
    if b.frame then
        b.frame.background = nil
        b.frame.color = nil
        b.frame.bordersize = 0
    end
    if b.label_widget then
        b.label_widget.fgcolor = Blitbuffer.COLOR_BLACK
        if b.label_widget.update then b.label_widget:update() end
    end
    b.enableDisable = function(self, enable)
        if enable then self:enable() else self:disableWithoutDimming() end
        if self.label_widget then
            self.label_widget.fgcolor = Blitbuffer.COLOR_BLACK
            if self.label_widget.update then self.label_widget:update() end
        end
    end
    return b
end


local wrapTitle = UiKit.wrap_title

-- 中文数字 → 阿拉伯数字（章节号用）。后端常返回「第一百二十一章」这种中文数字， 它比「第121章」宽一倍，会把标题和右侧「在读」挤出屏幕。逐字符按位/单位累加。
local CN_DIGITS = {
    ["零"]=0, ["〇"]=0, ["一"]=1, ["二"]=2, ["两"]=2, ["三"]=3, ["四"]=4,
    ["五"]=5, ["六"]=6, ["七"]=7, ["八"]=8, ["九"]=9,
}
local CN_UNITS = { ["十"]=10, ["百"]=100, ["千"]=1000 }
local function cnToNumber(s)
    local total, section, digit = 0, 0, 0
    local i = 1
    while i <= #s do
        -- 按 UTF-8 首字节判断字符长度（中文数字都是 3 字节）
        local b = s:byte(i)
        local len = (b < 0x80) and 1 or ((b < 0xE0) and 2 or ((b < 0xF0) and 3 or 4))
        local ch = s:sub(i, i + len - 1)
        i = i + len
        local d = CN_DIGITS[ch]
        if d then
            digit = d
        else
            local u = CN_UNITS[ch]
            if u then
                section = section + (digit == 0 and 1 or digit) * u
                digit = 0
            elseif ch == "万" then
                total = total + (section + digit) * 10000
                section, digit = 0, 0
            end
        end
    end
    return total + section + digit
end

-- 判断一节纯数字串是否已是阿拉伯数字（半角/全角）。 不能用 [0-9０-９] 字节字符类：Lua 按字节匹配，中文「四」(E5 9B 9B)、
-- 「五」(E4 BA 94)、「九」(E4 B9 9D) 的首字节落在全角数字 [０-９] 的字节范围内， 会被误判为数字而放行——这正是「第四/五/九章」没转、其它中文章却转了的原因。
-- 改用逐 UTF-8 字符的数值区间比较（字符串比较按字节序，同长度中文不会误入）。
local function isArabicDigits(s)
    if s == "" then return false end
    local i = 1
    while i <= #s do
        local b = s:byte(i)
        local len = (b < 0x80) and 1 or ((b < 0xE0) and 2 or ((b < 0xF0) and 3 or 4))
        local ch = s:sub(i, i + len - 1)
        i = i + len
        if not ((ch >= "0" and ch <= "9") or (ch >= "０" and ch <= "９")) then
            return false
        end
    end
    return true
end

-- 把「第NN章」里的中文数字规范成阿拉伯数字，减轻宽度压力。 「第一百二十一章」→「第121章」；已是阿拉伯数字的原样保留。
local function normalizeChapterNo(no)
    -- 先按「第 … 章」取中间串，绕开字节字符类对多字节汉字的边界误判。
    local inner = no:match("^第%s*(.-)%s*章$")
    if not inner or inner == "" then return no end
    local bare = inner:gsub("%s", "")
    if isArabicDigits(bare) then return no end  -- 已是阿拉伯数字（半角/全角）
    local n = cnToNumber(bare)
    if n > 0 then return "第" .. tostring(n) .. "章" end
    return no
end

-- 把章节标题拆成「章节号 + 正文标题」两列（对应 toc-kit 的 .chapter__no / .chapter__title）。
-- 后端标题形如「第108章 赫赫威名的锦帆贼」「第113章：油盐不进」「第 5 章.xxx」； 拆不出来就整段当标题、章节号留空，避免误伤没有编号的卷名/番外。
local function splitChapterNo(text)
    local s = tostring(text or "")
    -- 第一步：只取「第NN章」前缀。中文/阿拉伯数字均可，允许「第 108 章」中的空格。
    local no, rest = s:match("^(第%s*[0-9０-９一二三四五六七八九十百千零〇两万]+%s*章)(.-)$")
    if not no then return "", s end
    no = normalizeChapterNo(no)
    -- 第二步：剥掉标题开头的一个分隔符 + 空白。多字节标点（：·）必须作为整体 用 gsub 按字符串替换，不能放进 Lua 字符类（按字节匹配会切碎 UTF-8 留下乱码）。
    local seps = { "：", ":", ".", "·", "-", "—", " " }
    for _, sep in ipairs(seps) do
        if rest:sub(1, #sep) == sep then rest = rest:sub(#sep + 1); break end
    end
    rest = rest:match("^%s*(.-)$") or rest
    if rest == "" then return no, "" end
    return no, rest
end

-- - 0.6.147：从章节标题里取「章号」（阿拉伯数字，中文数字已归一化）。取不到返回 nil。 - 工具栏的「第 N / M 章」和目录行上的「第 N 章」必须同源：章节表第一条是「序章」时，
-- - 列表位置 421 对应的标题写的是「第四百二十章」，两处各显示一套编号就会被当成错章。
function CatalogView.chapterNo(text)
    local no = splitChapterNo(text)
    -- 0.6.235：漫画标题是「第334话2 交流会」，旧解析只认「章」，取不到就退回列表下标 （菜单栏写成第559/982章，和左边的第334话对不上）。话号同样算章号。
    if no == "" then return tonumber(tostring(text or ""):match("第%s*([0-9]+)%s*话")) end
    local n = tonumber(no:match("第%s*(%d+)%s*章"))
    return n
end

-- - 0.6.153：工具栏用的「章号 + 标题」文本，章号与目录行同源（阿拉伯数字）。 - 「第四百二十章 建安五年，多事之秋」→「第420章 建安五年，多事之秋」； -
-- 无编号条目（序章/番外）没有「第N章」前缀，原样返回，不硬塞编号。 - 0.6.235：位置格的「第 N / M」：N 取标题编号（漫画取话号），M 取最后一话的编号； -
-- 两处都取不到才退回列表下标 / 条目总数，绝不把下标和话号混着显示。
function CatalogView.chapterPos(chapters, index, total)
    local ch = chapters and chapters[index]
    local n = ch and CatalogView.chapterNo(ch.title or ch.name)
    local last = chapters and chapters[tonumber(total) or #chapters]
    local m = last and CatalogView.chapterNo(last.title or last.name)
    return tonumber(n) or index, tonumber(m) or total
end

--- 目录页头「共 N 话 / 共 N 章」：漫画用「话」，小说用「章」。
function CatalogView.countLabel(total, is_comic)
    return T(is_comic and _("共 %1 话") or _("共 %1 章"), tostring(tonumber(total) or 0))
end

function CatalogView.posLabel(chapters, index, total, is_comic)
    local no, tot = CatalogView.chapterPos(chapters, index, total)
    return T(is_comic and _("第 %1 / %2 话") or _("第 %1 / %2 章"), tostring(no), tostring(tot))
end

function CatalogView.chapterLabel(text)
    local s = tostring(text or "")
    if s == "" then return s end
    local no, rest = splitChapterNo(s)
    if no == "" then return s end
    if rest == "" then return no end
    return no .. " " .. rest
end

-- 目录章节行：Kindle E-Ink 灰度递进三态（参考 toc-kit/styles/components.css）。 只写白天源色；夜间由系统整屏反色，正好得到设计稿的「反色」效果。
--   · 普通：白底黑字，常规字重，章节号浅灰 · 已就绪 active/cached：中深灰底(0x66) + 反白字加粗——下载中与已缓存同色
--   · 当前 / 选中：黑底反白字加粗 + 左侧指示条 + 「在读」标签——最强焦点 灰度递进：白(0xFF) → 中深灰(0x66) → 黑(0x00)。
-- 0.6.94：中间档从 0xCC 调深到 0x66。整屏反色后三档为 0x00 / 0x99 / 0xFF， 原来 0xCC 反色成 0x33 与纯黑底只差 0x33，夜间两档深色块挤在一起难分辨。
local ChapterRow = InputContainer:extend{
    text = nil, width = nil, height = nil, gap = 0,
    chapter_index = nil,      -- 对应 chapters 的真实下标，供局部刷新查状态
    is_current = false, is_selected = false, cache_state = nil, callback = nil,
}

-- 目录四态（0.6.295 把 active 从 cached 里拆出来，白天）：
--   · current / selected（在读）：中灰底(0x66) + 反白字加粗 + 指示条 +「在读」
--   · active（正在下）：深灰底(0x99) + 黑字，无指示条无标签
--   · cached（已缓存）：浅灰底(0xBB) + 黑字，无指示条无标签
--   · 普通：白底黑字
-- 0.6.295（#1）：active 原来和 cached 同为 0xBB，后台每缓存完一章，目录里只是
-- 「同一块浅灰往下挪一格」，用户看不到「这一章正在下」，观感就是灰块乱跳、样式不连贯。
-- 拆成 0x99 后：正在下比已缓存深一档，灰块推进时能看出「深灰→浅灰」的落定过程。
-- 三档间距均为 0x33（0x66 / 0x99 / 0xBB），等距排列。
-- 夜间不另设调色板：KOReader 的夜间模式是对整帧做反色，白天这四档反色后分别是
-- 0x99 底黑字 / 0x66 底白字 / 0x44 底白字 / 黑底白字，层次仍然拉开（在读最亮、
-- 正在下次之、缓存再次、普通最暗），所以只要把白天四档定准，夜晚自动对应。
function ChapterRow:colors()
    if self.is_current or self.is_selected then
        -- 在读：中灰底反白（原来纯黑底，整块太重），细边框勾轮廓
        return Blitbuffer.COLOR_GRAY_6, Blitbuffer.COLOR_WHITE, Blitbuffer.COLOR_GRAY_4
    end
    if self.cache_state == "active" then
        -- 正在下：深灰底黑字，比已缓存深一档，边界与底色同色保持圆角干净
        return Blitbuffer.COLOR_GRAY_9, Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_GRAY_9
    end
    if self.cache_state == "cached" then
        -- 已缓存：浅灰底黑字
        return Blitbuffer.COLOR_GRAY_B, Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_GRAY_B
    end
    -- 普通：白底黑字
    return Blitbuffer.COLOR_WHITE, Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_GRAY_D
end

-- 状态变化时就地重建行内容（供局部刷新调用，避免整页重建黑闪）。 只重建 widget 树，不改 dimen/ges_events，所以不影响焦点与点击。
function ChapterRow:rebuild()
    local pad = scaled(12)
    local bg, fg, border = self:colors()
    local is_cur = self.is_current or self.is_selected
    local is_active = (not is_cur) and self.cache_state == "active"
    local is_cached = (not is_cur) and self.cache_state == "cached"
    local box_w = math.max(scaled(20), self.width)
    local box_h = math.max(scaled(20), self.height - self.gap)

    local no_text, title_text = splitChapterNo(self.text)
    if title_text == "" then title_text = no_text end

    -- 章节号：当前章放大；三态都用各自前景色（黑底反白 / 灰底深字）；普通浅灰。
    local no_face = Font:getFace("tfont", scaled(is_cur and 17 or 14))
    local title_face = Font:getFace("cfont", scaled(15))
    -- 章节号字色：四态用状态前景色（active 深灰底 / cached 浅灰底，均为黑字），普通浅灰。
    local no_fg = (is_cur or is_active or is_cached) and fg or Blitbuffer.COLOR_GRAY_6
    -- 三态一律粗字（active/cached/current），普通章常规字重。
    local no_bold = is_cur or is_active or is_cached
    local title_bold = is_cur or is_active or is_cached

    -- 右侧标记：只有当前章「在读」；active/cached 无标签，保持单一焦点。
    local mark_text = is_cur and _("在读") or nil

    -- 章节号不设 max_width，取自然宽度，保证「第121章」完整显示。
    local no_widget = TextWidget:new{
        text = no_text, face = no_face, bold = no_bold, fgcolor = no_fg,
    }
    local no_w = no_widget:getSize().w
    local gap_no_title = scaled(6)
    local gap_title_mark = scaled(4)
    local mark_widget = mark_text and TextWidget:new{
        text = mark_text, face = Font:getFace("cfont", scaled(12)),
        bold = true, fgcolor = fg,
    } or nil
    local mark_w = mark_widget and mark_widget:getSize().w or 0
    -- 标题可用宽度：右侧先给「在读」留出自然宽度，避免标题挤掉标签。
    local title_max = box_w - 2 * pad - no_w - mark_w - gap_no_title - gap_title_mark
    local title_widget = TextWidget:new{
        text = title_text, face = title_face,
        bold = title_bold, fgcolor = fg,
        max_width = math.max(1, title_max),
    }
    local title_w = title_widget:getSize().w

    local row = HorizontalGroup:new{
        align = "center",
        no_widget,
        HorizontalSpan:new{ width = gap_no_title },
        title_widget,
    }
    if mark_widget then
        -- 「在读」右对齐：标题左侧留白 = 剩余空间，把标签顶到行右边缘； 标题短时留白大，长时留白自动收敛，始终贴右且不与标题重叠。
        local filler = math.max(0, title_max - title_w)
        row[#row + 1] = HorizontalSpan:new{ width = filler }
        row[#row + 1] = HorizontalSpan:new{ width = gap_title_mark }
        row[#row + 1] = mark_widget
    end

    local content = row
    -- 左侧指示条：只有当前章有（唯一带指示条 + 「在读」的状态）。 active 已回退为单一焦点（中灰底+粗字），不再有指示条。
    if is_cur then
        local bar_w = scaled(4)
        local bar_h = math.floor(box_h * 0.62)
        local indicator = Widget:new{ dimen = Geom:new{ w = bar_w, h = bar_h } }
        function indicator:paintTo(bb, x, y)
            bb:paintRect(x, y, bar_w, bar_h, fg)
        end
        content = HorizontalGroup:new{
            align = "center",
            indicator,
            HorizontalSpan:new{ width = scaled(2) },
            row,
        }
    end

    local tw_h = math.max(no_widget:getSize().h, title_widget:getSize().h)
    self.frame = FrameContainer:new{
        bordersize = is_cur and 1 or 0, color = border, radius = scaled(6),
        margin = 0, padding = 0,
        padding_left = pad, padding_right = pad,
        padding_top = math.max(0, math.floor((box_h - tw_h) / 2)),
        padding_bottom = 0,
        background = bg,
        width = box_w, height = box_h,
        content,
    }
    self[1] = self.frame
end

function ChapterRow:init()
    self:rebuild()
    self.dimen = Geom:new{ w = self.width, h = self.height }
    self.ges_events = {
        Tap = { GestureRange:new{ ges = "tap", range = self.dimen } },
    }
end

-- 状态变化时就地更新：state 为 "active"/"cached"/nil。 返回 true 表示状态确实变了（调用方据此决定是否刷这一行）。
function ChapterRow:refreshCacheState(state)
    if self.cache_state == state then return false end
    self.cache_state = state
    self:rebuild()
    return true
end

function ChapterRow:onTap()
    if self.callback then self.callback() end
    return true
end

function ChapterRow:onFocus()
    -- 只给普通章（白底）加聚焦底色；三态（黑/深灰/中灰底）都不能被覆盖。
    local special = self.is_current or self.is_selected
        or self.cache_state == "active" or self.cache_state == "cached"
    if not special then
        self.frame.background = Blitbuffer.COLOR_GRAY_E
        UIManager:setDirty(self, "ui")
    end
    return true
end

function ChapterRow:onUnfocus()
    self.frame.background = (self:colors())
    UIManager:setDirty(self, "ui")
    return true
end

function CatalogView.computeLayout()
    -- 0.6.232：实现在 xread/ui/layout.lua（Layout.catalog），这里只保留入口。
    return Layout.catalog()
end

-- 小黑按钮（白字），用于“去底部”。

local MiniButton = InputContainer:extend{

    text = nil, width = nil, height = nil, callback = nil,

}

function MiniButton:init()

    local tw = TextWidget:new{

        text = self.text,

        face = Font:getFace("cfont", scaled(14)),

        fgcolor = Blitbuffer.COLOR_WHITE,

        max_width = self.width - scaled(12),

    }

    self.frame = FrameContainer:new{

        bordersize = 0, padding = 0, margin = 0,

        background = Blitbuffer.COLOR_BLACK,

        width = self.width, height = self.height,

        CenterContainer:new{

            dimen = Geom:new{ w = self.width, h = self.height }, tw,

        },

    }

    self[1] = CenterContainer:new{

        dimen = Geom:new{ w = self.width, h = self.height }, self.frame,

    }

    self.dimen = Geom:new{ w = self.width, h = self.height }

    self.ges_events = {

        Tap = { GestureRange:new{ ges = "tap", range = self.dimen } },

    }

end

function MiniButton:onTap()

    if self.callback then self.callback() end

    return true

end
function CatalogView:init()
    Perf.begin("catalog_build")
    local chapters = self.chapters or {}

    local L = CatalogView.computeLayout()

    self.layout = L

    self.dimen = Geom:new{ x = 0, y = 0, w = L.screen_w, h = L.screen_h }

    if Device:hasKeys() then

        self.key_events.Close = { { Device.input.group.Back } }

    end

    local page_size = L.page_size

    self._page_size = page_size   -- 报活签名要用（self.layout 后面会被换成 focus_rows）

    local page_count = math.max(1, math.ceil(#chapters / page_size))

    if self.page < 1 then self.page = 1 end

    if self.page > page_count then self.page = page_count end

    self.page_count = page_count

    local first = (self.page - 1) * page_size + 1

    local last = math.min(#chapters, first + page_size - 1)
    -- 左栏：封面 + 书名 + 作者 + 进度 + 书架按钮

    local inner_left_w = L.left_w - 2 * L.pad

    local cover_w = inner_left_w - scaled(12)

    local cover_h = math.floor(cover_w / 0.75 + 0.5)

    local max_cover_h = L.body_h - 2 * L.pad - scaled(250)

    if cover_h > max_cover_h then

        cover_h = math.max(1, max_cover_h)

        cover_w = math.floor(cover_h * 0.75 + 0.5)

    end

    local cover_widget

    if self.cover_path then

        local ok, img = Safe.safe(function()

            local w = ImageWidget:new{

                file = self.cover_path, width = cover_w, height = cover_h,

            }

            w:getSize()

            return w

        end)

        if ok and img then cover_widget = img end

    end

    if not cover_widget then

        cover_widget = FrameContainer:new{

            bordersize = 1, color = Blitbuffer.COLOR_GRAY_D,

            background = Blitbuffer.COLOR_WHITE,

            width = cover_w, height = cover_h,

            CenterContainer:new{

                dimen = Geom:new{ w = cover_w, h = cover_h },

                TextWidget:new{

                    text = _("无封面"),

                    face = Font:getFace("cfont", scaled(16)),

                    fgcolor = Blitbuffer.COLOR_GRAY_B,

                },

            },

        }

    end

    local title_w = inner_left_w - scaled(4)

    local title_face = Font:getFace("tfont", scaled(15))

    local title_line1, title_line2 = wrapTitle(self.book.name or "?", title_face, title_w)

    local title_line_h = math.floor(title_face.size * 1.22)

    local function titleLine(text)

        return CenterContainer:new{

            dimen = Geom:new{ w = title_w, h = title_line_h },

            TextWidget:new{

                text = text, face = title_face, padding = 0,

                max_width = title_w, fgcolor = Blitbuffer.COLOR_BLACK,

            },

        }

    end

    local title_h = title_line_h * 2

    local title_widget = VerticalGroup:new{

        align = "center",

        titleLine(title_line1),

        titleLine(title_line2),

    }

    -- 作者行只留作者名（用户要求去掉「作者」二字）：这一行位置固定、 下面紧跟「已读 3 / 269 章」，不加标签也不会认错成别的信息。
    local author_name = tostring(self.book.author or "")
    if author_name == "" then author_name = "—" end
    local author_widget = TextWidget:new{

        text = author_name,

        face = Font:getFace("cfont", scaled(13)),

        fgcolor = Blitbuffer.COLOR_GRAY_6,

        max_width = inner_left_w,

    }

    local total = tonumber(self.book.totalChapterNum) or #chapters

    local dur = tonumber(self.dur_index) or 0

    -- 0.6.292：dur 是后端 0-based 下标（第 1 章 = 0），直接显示会整体少一章——
    -- 真机读到第 43 话，左栏写「已读 42/795」。展示统一 +1，与首页
    -- 「已读 · 第 N 章」的 dur + 1 口径一致；下面的在读高亮仍用 0-based 的 dur。
    local dur_read = dur + 1

    -- 紧凑格式「已读 126/803」：KPW3 左栏很窄，带空格和「章」的三位数版本 （已读 126 / 803 章）会被截成「已读 126 / 8…」。去空格/去「章」并降一号字。
    local progress_widget = TextWidget:new{

        text = T(_("已读 %1/%2"), tostring(dur_read), tostring(total)),

        face = Font:getFace("cfont", scaled(12)),

        fgcolor = Blitbuffer.COLOR_GRAY_6,

        max_width = inner_left_w,

    }

    local btn_w = inner_left_w

    local btn_h = scaled(36)

    -- 从书架进来时是“书架/目录”，从阅读器里呼出时是“返回/目录”

    local back_label = self.back_label or _("书架")

    -- 返回按钮旁边放「目录」按钮（跳目录第一页），两个按钮平分宽度

    local half_btn_w = math.max(scaled(40), math.floor((btn_w - scaled(10)) / 2))

    local back_btn = flat_button{

        text = back_label, width = half_btn_w, height = btn_h,

        text_font_size = scaled(15), bordersize = 1, radius = scaled(6),

        -- 透明无底黑字（flat_button 会清掉 frame 底色）

        callback = function() if self.on_back then self.on_back() end end,

    }

    -- 「倒序 / 正序」：按钮上写的是「点一下会切到的方向」， 正序时显示「倒序」，倒序时显示「正序」，点了列表立刻翻过来。
    local order_btn = flat_button{

        text = (self.order == "desc") and _("正序") or _("倒序"),

        width = btn_w - half_btn_w - scaled(10), height = btn_h,

        text_font_size = scaled(15), bordersize = 1, radius = scaled(6),

        -- 透明无底黑字（flat_button 会清掉 frame 底色）

        callback = function()
            if self.on_order_toggle then
                self.on_order_toggle(self.order == "desc" and "asc" or "desc")
            end
        end,

    }

    if Autotest.enabled() then
        local function bg_name(btn)
            local frame = btn and btn.frame
            return (frame and frame.background) and tostring(frame.background) or "transparent"
        end
        Autotest.logf("catalog_buttons back_bg=%s order_bg=%s nav_bg=transparent text=black",
            bg_name(back_btn), bg_name(order_btn))
        Autotest.flush()
    end


    local left_buttons = HorizontalGroup:new{

        back_btn,

        HorizontalSpan:new{ width = scaled(10) },

        order_btn,

    }

    -- 封面顶部留出一点空隙（下移），并计入占用高度

    local cover_top_gap = scaled(10)

    local used = cover_top_gap + cover_h + scaled(12) + title_h + scaled(8)

        + author_widget:getSize().h + scaled(4) + progress_widget:getSize().h

        + scaled(14) + btn_h

    local filler = math.max(scaled(4), L.body_h - 2 * L.pad - used - scaled(18))

    local left_frame = FrameContainer:new{

        bordersize = 0, padding = L.pad, margin = 0,

        background = Blitbuffer.COLOR_WHITE,

        width = L.left_w, height = L.body_h,

        VerticalGroup:new{

            align = "center",

            VerticalSpan:new{ width = cover_top_gap },

            cover_widget,

            VerticalSpan:new{ width = scaled(12) },

            title_widget,

            VerticalSpan:new{ width = scaled(8) },

            author_widget,

            VerticalSpan:new{ width = scaled(4) },

            progress_widget,

            VerticalSpan:new{ width = filler },

            left_buttons,

        },

    }

    -- 固定左栏占位，避免内容略高把整个底栏顶出屏幕。

    local left = CenterContainer:new{

        dimen = Geom:new{ w = L.left_w, h = L.body_h },

        left_frame,

    }

    -- 中缝

    local divider_widget = LineWidget:new{

        dimen = Geom:new{ w = 1, h = L.body_h },

        background = Blitbuffer.COLOR_BLACK,

    }

    -- 右栏：书名 + 跳末页 + 章节列表

    local name_widget = TextWidget:new{

        text = _("目录"),

        face = Font:getFace("tfont", scaled(16)),

        bold = true,

        max_width = L.right_w - scaled(140),

    }

    -- 右上「共 N 章」计数（toc-kit 的 .toc__count），弱化灰色。
    local total_chapters = tonumber(self.book.totalChapterNum) or #chapters
    local is_comic = LocalUtil.isComicBook(self.book) and true or false
    local count_widget = TextWidget:new{
        text = CatalogView.countLabel(total_chapters, is_comic),
        face = Font:getFace("cfont", scaled(12)),
        fgcolor = Blitbuffer.COLOR_GRAY_6,
        max_width = scaled(120),
    }

    local header_fill = math.max(scaled(8),

        L.right_w - name_widget:getSize().w - count_widget:getSize().w - scaled(24))

    local right_header = FrameContainer:new{

        bordersize = 0, padding = 0, margin = 0,

        background = Blitbuffer.COLOR_WHITE,

        width = L.right_w, height = L.right_header_h,

        HorizontalGroup:new{

            name_widget,

            HorizontalSpan:new{ width = header_fill },

            count_widget,

        },

    }

    local chapter_rows = {}
    local chapter_count = #chapters
    local order = (self.order == "desc") and "desc" or "asc"

    -- 倒序时列表从最后一章往前排。pos 是「当前排序下的第几章」， 换算回 chapters 的真实下标后再取标题 / 缓存状态 / 跳转目标。
    local function bookIndex(pos)
        if order == "desc" then return chapter_count - pos + 1 end
        return pos
    end

    local grid = VerticalGroup:new{ align = "left" }
    local selected = self.selected_index
    local pos = first
    while pos <= last do
        local bi = bookIndex(pos)
        local ch = chapters[bi] or {}
        -- 标题不再追加「· 预加载中」：三态靠底色 + 字重区分 （下载中=中灰粗字 / 已缓存=深灰粗字反白 / 当前章=黑底+指示条+「在读」）。
        local label = ch.title or (_("第") .. bi .. _("章"))
        local cache_state = self.cache_fn and self.cache_fn(bi) or nil
        local row = ChapterRow:new{
            text = label,
            width = L.cell_w,
            height = L.row_h,
            gap = L.gap,
            chapter_index = bi,   -- 供局部刷新时查状态
            is_current = (bi - 1 == dur),
            is_selected = (selected ~= nil and bi == selected),
            cache_state = cache_state,
            callback = function()
                -- 点中的这一章立刻记为「打算跳转的章节」，让它单独加粗； 当前章由 is_current 负责，其它普通章保持常规字重。
                self.selected_index = bi
                if self.on_select then self.on_select(bi) end
            end,
        }
        grid[#grid + 1] = row
        chapter_rows[#chapter_rows + 1] = row
        pos = pos + 1
    end

    -- 0.6.271（#4）：CenterContainer 会把「比可视区矮」的 grid 垂直居中，所以只把
    -- center_off 改成 0 是没用的（末页仍然居中，真机就是这样）。这里在 grid 下面补
    -- 一段弹性空白，把包裹后的高度撑满可视区，CenterContainer 无差可居，grid 就
    -- 真正从顶部起排。
    local list_body_h = math.max(1, L.body_h - L.right_header_h - 1)
    local grid_filler = math.max(0, list_body_h - #chapter_rows * L.row_h)
    -- 章节区底色比格子深一档：格子之间露出来的那条就是缝。
    local right = FrameContainer:new{
        bordersize = 0, padding = 0, margin = 0,
        background = Blitbuffer.COLOR_GRAY_E,
        width = L.right_w, height = L.body_h,
        VerticalGroup:new{
            align = "left",
            right_header,
            LineWidget:new{
                dimen = Geom:new{ w = L.right_w, h = 1 },
                background = Blitbuffer.COLOR_BLACK,
            },
            CenterContainer:new{
                dimen = Geom:new{ w = L.right_w, h = list_body_h },
                VerticalGroup:new{ align = "left", grid,
                    VerticalSpan:new{ width = grid_filler } },
            },
        },
    }

    -- 底部分页

    local btn_margin = scaled(7)

    -- 0.6.126：从 28 提到 34，给字号 scaled(14) 的中文足够垂直余量， 消除 padding=0 之后仍残留的「底部一丝被切」。footer_h 同步 +6 保持对称。
    local nav_h = scaled(34)

    local half = math.floor(L.screen_w / 2)

    local function newNavButton(text, width, enabled, callback)

        return flat_button{

            text = text, width = width, height = nav_h,

            enabled = enabled, callback = callback,

            -- 0.6.125：必须显式 padding=0。KOReader Button 默认 padding=Size.padding.button，
            -- 会把按钮实际高度撑成 nav_h + 2*padding(+border)，而底栏给这一行只留了 nav_h=scaled(28)，溢出的下半截被底栏边框裁掉——真机表现为「上一页/下一页」
            -- 只显示上半截字，而同一行没有 padding 的「24 / 36」(CenterContainer) 完整。
            -- 显式置 0 后按钮高度精确等于 nav_h，与底栏 VerticalSpan 预留高度对齐。
            text_font_size = scaled(14), bordersize = 1, radius = 0, margin = 0,
            padding = 0, padding_h = 0, padding_v = 0,

            -- 透明无底黑字；禁用态也保持黑字（flat_button 覆盖 enableDisable）

        }

    end

    local info_w = scaled(96)

    -- 留出左右边距，别让「上一页」的边框贴到屏幕边被裁掉
    local nav_w = math.max(scaled(60), half - info_w / 2 - scaled(14))

    local prev = newNavButton(_("上一页"), nav_w, self.page > 1,

        function() self:onPageChanged(self.page - 1) end)

    local next = newNavButton(_("下一页"), nav_w, self.page < page_count,

        function() self:onPageChanged(self.page + 1) end)

    local page_info = CenterContainer:new{

        dimen = Geom:new{ w = info_w, h = nav_h },

        TextWidget:new{

            text = T(_("%1 / %2"), tostring(self.page), tostring(page_count)),

            face = Font:getFace("cfont", scaled(14)),

            bold = true,

            fgcolor = Blitbuffer.COLOR_BLACK,

        },

    }

    local footer = FrameContainer:new{

        bordersize = 0, padding = 0, margin = 0,

        background = Blitbuffer.COLOR_WHITE,

        width = L.screen_w, height = L.footer_h,

        VerticalGroup:new{

            align = "center",

            VerticalSpan:new{ width = btn_margin },

            HorizontalGroup:new{ prev, HorizontalSpan:new{ width = scaled(4) }, page_info,
                HorizontalSpan:new{ width = scaled(4) }, next },

            VerticalSpan:new{ width = math.max(0, L.footer_h - btn_margin - nav_h) },

        },

    }

    self[1] = FrameContainer:new{

        background = Blitbuffer.COLOR_WHITE,

        bordersize = 0, padding = 0, margin = 0,

        dimen = self.dimen:copy(),

        VerticalGroup:new{

            align = "left",

            HorizontalGroup:new{ left, divider_widget, right },

            footer,

        },

    }

    self._page_buttons = { prev, next }

    local focus_rows = { { back_btn, order_btn }, chapter_rows, { prev, next } }

    self.layout = focus_rows

    self._focus_rows = focus_rows

    -- 预加载高亮：状态变化时局部刷新变化的行（而非整页重建 + full 刷）。 记录列表区几何，供 _refreshCacheRows 计算脏行区域。
    self._layout = L
    self._chapter_rows = chapter_rows
    do
        -- 右侧列表在 CenterContainer 内垂直居中；算出 grid 顶部绝对 y 与左边界 x。
        -- 0.6.265（#1）：末页 grid 比可视区矮时原来居中，改成始终从顶部起排。
        local center_off = 0
        self._list_top_y = L.header_h + L.right_header_h + 1 + center_off
        self._list_x = L.left_w + L.divider
    end

    if self.cache_fn then

        self._cache_sig = self:_cacheSignature()

        self._cache_idle = 0

        self:_scheduleCacheTick()

    end

    Perf.finish("catalog_build", "rows=" .. tostring(self._page_size or 0))

end

function CatalogView:_cacheSignature()

    local chapters = self.chapters or {}

    local page_size = self._page_size or 12

    local first = (self.page - 1) * page_size + 1

    local last = math.min(#chapters, first + page_size - 1)

    local sig = {}

    for i = first, last do

        sig[#sig + 1] = tostring(self.cache_fn and self.cache_fn(i) or "")

    end

    return table.concat(sig, ",")

end

-- 预加载高亮的轮询：1.5s 一次（对当前页 12 章各一次 stat）， 连续 80 次（约 2 分钟）没有任何变化就自动停 —— 目录页常开着不动时
-- 不该一直占 CPU；用户翻页/重开目录会重新建视图，轮询自然恢复。
local CACHE_TICK_INTERVAL = 2.0
local CACHE_TICK_MAX_IDLE = 80

-- 缓存状态变化时，只就地重建变化的那几行并局部刷新，不再整页重建 + full 刷。 这样灰底块从一章移到下一章时只有两行闪一下，用户能看清「下载中→已缓存」的推进；
-- 也避免整页黑闪把它盖过去（KPW3 上尤其明显）。 坐标算不准 / 行没记下标时返回 false，让调用方回退到整页重建（保底）。
function CatalogView:_refreshCacheRows()
    if not self.cache_fn or not self._chapter_rows then return false end
    local L = self._layout
    if not L then return false end

    local dirty = false
    local min_y, max_y = math.huge, 0
    for idx, row in ipairs(self._chapter_rows) do
        local bi = row.chapter_index
        if not bi then return false end
        local state = self.cache_fn(bi) or nil
        if row:refreshCacheState(state) then
            dirty = true
            -- 该行在列表中的绝对 y：列表顶 + (第几行-1)*行高。
            -- 0.6.274（#2）：原来按 (行高+gap) 递推，gap 只在行内留白、并不参与排布，
            -- 于是第 n 行的脏区往下偏 (n-1)*gap：灰块被裁成半条、露出一截旧底，
            -- 就是用户反复看到的「目录项样式残留」。这里必须只乘行高。
            local y = self._list_top_y + (idx - 1) * L.row_h
            min_y = math.min(min_y, y)
            max_y = math.max(max_y, y + L.row_h)
        end
    end
    if not dirty then return true end  -- 状态没变（签名误报），无需刷

    -- 集合变化的行区域，做一次区域 full 刷：只闪这几行，清掉灰底块残影。
    -- 0.6.271（#3）：原来只按 cell_w + 行高刷，右侧和上下边缘落在脏区之外，留下的
    -- 旧像素就是用户看到的「灰块残缺」（真机 28/30/31 行边上一条白）。改成整列宽、
    -- 上下各多留一个 gap，保证一整行连同缝隙一起重画。
    -- 0.6.274（#2）：整列宽 + 上下各让出一个行内留白，保证灰块（含圆角、右侧留白、
    -- 行间那条缝）一起重画；行高与排布对上之后，脏区正好落在整行上。
    local region = Geom:new{
        x = self._list_x, y = math.max(0, min_y - L.gap),
        w = L.right_w, h = math.max(1, (max_y - min_y) + 2 * L.gap),
    }
    -- KOReader 区域刷必须走函数返回 mode+region（第三个参数直接传不生效）。
    Repaint.setDirty(self, function() return "full", region end)
    return true
end

function CatalogView:_scheduleCacheTick()

    self._cache_tick_key = self._cache_tick_key or ("catalog.cache_tick." .. tostring(self))

    Timer.after(self._cache_tick_key, CACHE_TICK_INTERVAL, function()

        if self._closed then return end

        local sig = self:_cacheSignature()

        if sig ~= self._cache_sig then

            self._cache_sig = sig

            -- 优先局部刷新；失败则回退到整页重建回调（保底，兼容旧行为）。
            if not self:_refreshCacheRows() then
                local cb = self.on_cache_changed
                if cb then Safe.safe(cb, self.page) end
            end

            -- 0.6.295（#3）：原来这里直接 return，轮询「一次变化即永久停摆」，
            -- 之后全靠 ChapterCache.setOnPut → _notifyCatalogCache 兜底。一旦状态变化
            -- 不走 put（外部清缓存 / 分片身份校验翻转 / 切书重进），目录灰底就停在上一拍。
            -- 回退分支里的 on_cache_changed 会整页重建并关掉本视图，此时必须停。
            if self._closed then return end

            self:_scheduleCacheTick()

            return

        end

        self._cache_idle = (self._cache_idle or 0) + 1

        if self._cache_idle >= CACHE_TICK_MAX_IDLE then return end

        self:_scheduleCacheTick()

    end)

end

-- 关闭/被覆盖时停掉预加载高亮的轮询

function CatalogView:onCloseWidget()

    self._closed = true

    if self._cache_tick_key then Timer.cancel(self._cache_tick_key) end

    -- 目录页每次翻页都整页重建，旧页的封面 Blitbuffer 归 widget 所有， 不在这里回收就会一直堆着（翻几十页后低内存设备明显变卡）。
    UiKit.release_tree(self[1])

end

function CatalogView:onClose()

    self._closed = true

    if self._cache_tick_key then Timer.cancel(self._cache_tick_key) end

end

function CatalogView:onPageChanged(new_page)

    if self.on_page_changed then self.on_page_changed(new_page) end

    return true

end

-- 目录页是整屏覆盖层，显式刷白，避免 e-ink 局部刷新留下文件管理器残影。

function CatalogView:paintTo(bb, x, y)

    bb:paintRect(x, y, self.dimen.w, self.dimen.h, Blitbuffer.COLOR_WHITE)

    FocusManager.paintTo(self, bb, x, y)

end

return CatalogView
