local Safe = require("xread.core.err").scope("catalogview")
local LocalUtil = require("xread.core.local_util")
local Layout = require("xread.panels.layout")   -- 0.6.232：布局统一实现
-- xread.koplugin/xread/book/catalog_view.lua
-- 自绘目录页：左侧书籍信息，右侧章节列表，底部分页。
local Autotest = require("xread.core.autotest")
local Timer = require("xread.core.timer")
local Blitbuffer    = require("ffi/blitbuffer")
local Geom          = require("ui/geometry")
local Font          = require("ui/font")
local Device        = require("device")
local GestureRange  = require("ui/gesturerange")
local UIManager     = require("ui/uimanager")
local ImageWidget   = require("ui/widget/imagewidget")
local Perf          = require("xread.core.perf")
local CacheStates   = require("xread.core.cache_states")
local CacheTick     = require("xread.core.cache_tick")
local TextWidget    = require("ui/widget/textwidget")
-- 补 TextWidget 缺失的静态宽度测量（见 text_metrics.lua）
require("xread.core.text_metrics")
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
local UiKit = require("xread.uikit.ui_kit")
local Repaint = require("xread.uikit.repaint")
local Pager = require("xread.uikit.pager")
local CatalogView = FocusManager:extend{
    -- 0.7.64：插件自有窗口标记（退出时由 XRead:onExit 一并关闭）。
    _xread_owned = true,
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
local ChapterNo = require("xread.core.chapter_no")
-- 0.6.297：章号解析下沉到 xread/core/chapter_no.lua（纯函数、可单测），
-- 目录左栏 / 页头 / 目录行 / 首页 hero / 页尾 / 菜单栏全部走同一份口径。
-- 这里的函数名保持不变，其它模块仍在 require 本文件调用。
--- 取标题里的章号（阿拉伯数字，中文数字已归一化）。取不到返回 nil。漫画的「话」同样算章号。
function CatalogView.chapterNo(text)
    return ChapterNo.number(text)
end
--- 当前章号 + 总章数：标题编号优先，取不到才回退列表下标 / 后端 total。
function CatalogView.chapterPos(chapters, index, total)
    return ChapterNo.pos(chapters, index, total)
end
--- 目录页头「共 N 话 / 共 N 章」：漫画用「话」，小说用「章」。
function CatalogView.countLabel(total, is_comic)
    return T(is_comic and _("共 %1 话") or _("共 %1 章"), tostring(tonumber(total) or 0))
end
function CatalogView.posLabel(chapters, index, total, is_comic)
    local no, tot = ChapterNo.pos(chapters, index, total)
    return T(is_comic and _("第 %1 / %2 话") or _("第 %1 / %2 章"), tostring(no), tostring(tot))
end
--- 目录行「第N章 标题」：编号归一化，无编号条目（序章/番外/停更通知）原样返回。
function CatalogView.chapterLabel(text)
    return ChapterNo.label(text)
end
--- 总章数口径：最后一条可解析的编号（无编号条目不计入），解析不到才用后端 total。
function CatalogView.totalNo(chapters, total)
    return ChapterNo.total(chapters, total)
end
-- 目录行四态白天源色（夜间整屏反色后自动对应，视觉重量同步减一档）：
-- 在读 0x77 底反白字 + 0x55 细边；正在下 0xBB 底黑字；已缓存 0xDD 底黑字；普通白底黑字。
-- 色阶 0x77 → 0xBB → 0xDD → 0xFF；夜间反色后为 0x88 / 0x44 / 0x22 / 黑底，层次不变。
local ChapterRow = InputContainer:extend{
    text = nil, width = nil, height = nil, gap = 0,
    chapter_index = nil,      -- 对应 chapters 的真实下标，供局部刷新查状态
    is_current = false, is_selected = false, cache_state = nil, callback = nil,
}
function ChapterRow:colors()
    if self.is_current or self.is_selected then
        return Blitbuffer.COLOR_GRAY_7, Blitbuffer.COLOR_WHITE, Blitbuffer.COLOR_GRAY_5
    end
    if self.cache_state == "active" then
        return Blitbuffer.COLOR_GRAY_B, Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_GRAY_B
    end
    if self.cache_state == "cached" then
        return Blitbuffer.COLOR_GRAY_D, Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_GRAY_D
    end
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
    local no_text, title_text = ChapterNo.split(self.text)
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
    -- 0.6.232：实现在 xread/panels/layout.lua（Layout.catalog），这里只保留入口。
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
    -- 0.7.17：漫画判定必须早于首次签名。0.6.298 把 isComic 挪到「建行前」只算一次，但
    -- 签名在下面先跑，那时 _book_is_comic 还是 nil → state() 回退 isComicBook(book)，
    -- 小说书 12 行仍各 stat 一次，省下来的要等 2s 后第一拍轮询重算签名才生效。
    local is_comic = LocalUtil.isComic(self.book)
    self._book_is_comic = is_comic
    -- 0.6.299：一屏 12 行的缓存状态只算一次。原来建行算 12 次、紧接着签名又算 12 次
    -- （同一瞬间、同一页、同一本书），纯重复；现在建行 / 签名 / 局部刷色共用这份快照。
    if self.cache_fn then
        self._cache_sig = self:_cacheSignature()
    end
    -- 右栏：书名 + 跳末页 + 章节列表
    local name_widget = TextWidget:new{
        text = _("目录"),
        face = Font:getFace("tfont", scaled(16)),
        bold = true,
        max_width = L.right_w - scaled(140),
    }
    -- 右上「共 N 章」计数（toc-kit 的 .toc__count），弱化灰色。
    -- 0.6.297：页头总数与左栏/页尾同口径——最后一条的编号（无编号条目不计），
    -- 解析不到才回退后端 totalChapterNum。
    local total_chapters = CatalogView.totalNo(chapters, tonumber(self.book.totalChapterNum) or #chapters)
    -- 0.6.298：漫画判定是「整本书」的量，一屏 12 行结果恒定。这里算一次存到视图上，
    -- 每行的 cache_fn 直接传值（state() 不再逐行 stat）。页头「共 N 话/章」也用这一份。
    -- 0.7.17：计算已上移到 init 开头（必须早于 _cacheSignature），这里只复用。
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
    local list_top_gap = scaled(4)   -- 0.7.108：列表首行与顶部黑色分割线留出间距，不再贴线重合
    local header_actual_h = right_header:getSize().h
    local list_body_h = math.max(1, L.page_size * L.row_h)
    local list_top_y = L.header_h + header_actual_h + 1 + list_top_gap
    local bottom_line_y = list_top_y + list_body_h; local bottom_tail = math.max(0, L.body_h - bottom_line_y - 1)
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
    -- 0.6.292：dur 是后端 0-based 下标（第 1 章 = 0），直接显示会整体少一章。
    -- 0.6.297：再把「下标」改成「章号」——目录里夹着「停更通知/小剧场/请假条」这类
    -- 无编号条目时，下标会比标题编号大（《姻缘宝典》读到第194话，下标已到 196，
    -- 左栏就写成了「已读 196/458」）。分母同口径改成最后一条的编号（453），
    -- 与页尾/菜单栏的「第 194 / 453 话」完全一致。在读高亮仍用 0-based 的 dur（行位置）。
    local dur_read, dur_total = CatalogView.chapterPos(chapters, dur + 1, total)
    -- 紧凑格式「已读 126/803」：KPW3 左栏很窄，带空格和「章」的三位数版本 （已读 126 / 803 章）会被截成「已读 126 / 8…」。去空格/去「章」并降一号字。
    local progress_widget = TextWidget:new{
        text = T(_("已读 %1/%2"), tostring(dur_read), tostring(dur_total)),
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
    local cover_top_gap = header_actual_h; local bottom_gap = L.body_h - bottom_line_y
    local used = cover_top_gap + cover_widget:getSize().h + scaled(12) + title_widget:getSize().h + scaled(8)
        + author_widget:getSize().h + scaled(4) + progress_widget:getSize().h + left_buttons:getSize().h
    local filler = math.max(scaled(4), L.body_h - used - bottom_gap)
    local left_frame = FrameContainer:new{
        bordersize = 0, padding = 0, padding_left = L.pad, padding_right = L.pad, margin = 0,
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
            VerticalSpan:new{ width = bottom_gap },
        },
    }
    -- 固定左栏占位，避免内容略高把整个底栏顶出屏幕。
    local left = CenterContainer:new{
        dimen = Geom:new{ w = L.left_w, h = L.body_h },
        left_frame,
    }
    -- 中缝
    local divider_widget = LineWidget:new{
        dimen = Geom:new{ w = 1, h = L.body_h }, background = Blitbuffer.COLOR_BLACK,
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
    self._grid = grid
    local selected = self.selected_index
    local pos = first
    while pos <= last do
        local bi = bookIndex(pos)
        local ch = chapters[bi] or {}
        -- 标题不再追加「· 预加载中」：三态靠底色 + 字重区分 （下载中=中灰粗字 / 已缓存=深灰粗字反白 / 当前章=黑底+指示条+「在读」）。
        -- 0.6.297：目录行也走统一章号（「第四百二十章」→「第420章」），
        -- 和菜单栏中格/页尾的「第 420 / …」不会各显示一套编号。
        local label = CatalogView.chapterLabel(ch.title)
        if label == "" then label = T(_("第 %1 章"), tostring(bi)) end
        -- 0.6.299：直接取本页快照，不再逐行 cache_fn（签名那份已经算好了）
        local cache_state = self._cache_states and self._cache_states[bi] or nil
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
    -- 末页 grid 也撑满可视区，保持从顶部起排（0.6.271 #4）。
    self._list_top_gap, self._list_body_h, self._header_actual_h = list_top_gap, list_body_h, header_actual_h
    local grid_filler = math.max(0, list_body_h - #chapter_rows * L.row_h)
    local grid_filler_span = VerticalSpan:new{ width = grid_filler }
    self._grid_filler = grid_filler_span
    -- 章节区底色比格子略深一档（0xF4 浅灰，去掉旧 0xEE 粗灰边）：格子之间露出的就是缝；末行下方补底部分割线。
    local LIST_GAP_BG = (type(Blitbuffer.colorFromRGBA) == "function" and Blitbuffer.colorFromRGBA(0xF4, 0xF4, 0xF4, 0xFF)) or (Blitbuffer.Color8 and Blitbuffer.Color8(0xF4)) or Blitbuffer.COLOR_GRAY_E
    local right = FrameContainer:new{
        bordersize = 0, padding = 0, margin = 0,
        background = LIST_GAP_BG,
        width = L.right_w, height = L.body_h,
        VerticalGroup:new{
            align = "left",
            right_header,
            LineWidget:new{ dimen = Geom:new{ w = L.right_w, h = 1 }, background = Blitbuffer.COLOR_BLACK },
            VerticalSpan:new{ width = list_top_gap },
            CenterContainer:new{
                dimen = Geom:new{ w = L.right_w, h = list_body_h },
                VerticalGroup:new{ align = "left", grid, grid_filler_span },
            },
            LineWidget:new{ dimen = Geom:new{ w = L.right_w, h = 1 }, background = Blitbuffer.COLOR_BLACK },
            VerticalSpan:new{ width = bottom_tail },
        },
    }
    -- 0.7.108：底栏改用与「我的书架」同一套 Pager.footer（‹ 1 / N › 无边框箭头 + 页码）
    local footer_bar = Pager.footer(L.screen_w, L.footer_h, self.page, page_count,
        function(delta)
            if self._closed then return end
            self:onPageChanged(self.page + delta)
        end,
        { can_prev = self.page > 1, can_next = self.page < page_count })
    local info_w, info_h = scaled(96), scaled(34)
    local footer_y = L.header_h + L.body_h
    self._footer_info_region = Geom:new{
        x = math.floor((L.screen_w - info_w) / 2),
        y = footer_y + math.floor((L.footer_h - info_h) / 2), w = info_w, h = info_h }
    local arrow_w = Pager.arrowWidth(L.screen_w)
    self._footer_arrow_regions = {
        Geom:new{ x = 0, y = footer_y, w = arrow_w, h = L.footer_h },
        Geom:new{ x = L.screen_w - arrow_w, y = footer_y, w = arrow_w, h = L.footer_h },
    }
    self._footer_can_prev, self._footer_can_next = self.page > 1, self.page < page_count
    self._page_info_text = footer_bar[2] and footer_bar[2][1]
    self._page_buttons = { footer_bar[1], footer_bar[3] }
    self._order_btn = order_btn
    local footer = FrameContainer:new{
        bordersize = 0, padding = 0, margin = 0,
        background = Blitbuffer.COLOR_WHITE,
        width = L.screen_w, height = L.footer_h,
        footer_bar,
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
    local focus_rows = { { back_btn, order_btn }, chapter_rows, self._page_buttons }
    self.layout = focus_rows
    self._focus_rows = focus_rows
    -- 预加载高亮：状态变化时局部刷新变化的行（而非整页重建 + full 刷）。 记录列表区几何，供 _refreshCacheRows 计算脏行区域。
    self._layout = L
    self._chapter_rows = chapter_rows
    self._list_x = L.left_w + L.divider
    self._list_top_y = list_top_y
    -- 右侧目录区域滑动：上滑上一页，下滑下一页，左/右滑退出目录页。
    self._swipe_region = Geom:new{ x = self._list_x, y = L.header_h, w = L.right_w, h = L.body_h }
    self.ges_events = {
        CatalogSwipe = { GestureRange:new{ ges = "swipe", range = self._swipe_region } },
    }
    if self.cache_fn then
        -- 0.6.299：签名在建行前就算过了（见上面 self._cache_sig 那行），这里不再重算。
        self._cache_idle = 0
        self:_scheduleCacheTick()
    end
    Perf.finish("catalog_build", "rows=" .. tostring(self._page_size or 0))
end
function CatalogView:_cacheSignature()
    -- 0.6.299：循环下沉到 xread/core/cache_states.lua（纯函数、可单测）。
    -- 这里算出来的 states 同时供建行与 _refreshCacheRows 使用——签名说变了的行，
    -- 刷色时拿到的就是同一个值，不会出现「签名变了但刷色又算出别的」。
    local chapters = self.chapters or {}
    local page_size = self._page_size or 12
    local book_is_comic = self._book_is_comic
    local cache_fn = self.cache_fn
    local states, sig = CacheStates.collect(#chapters, self.page, page_size,
        self.order == "desc",
        function(bi) return cache_fn and cache_fn(bi, book_is_comic) or nil end)
    self._cache_states = states
    return sig
end
-- 预加载高亮的轮询：开书后 2s 一拍（对当前页各行一次 state()），静止 20s 后降到 4s，
-- 累计静止 160s 自停——目录页常开着不动时不该一直唤醒主线程；翻页/重开目录会重建视图，
-- 轮询自然恢复。时间策略在 xread/core/cache_tick.lua（0.6.300 从「2s×80 拍」改成按秒计）。
-- 缓存状态变化时，只就地重建变化的那几行并局部刷新，不再整页重建 + full 刷。 这样灰底块从一章移到下一章时只有两行闪一下，用户能看清「下载中→已缓存」的推进；
-- 也避免整页黑闪把它盖过去（KPW3 上尤其明显）。 坐标算不准 / 行没记下标时返回 false，让调用方回退到整页重建（保底）。
function CatalogView:_refreshCacheRows()
    if not self.cache_fn or not self._chapter_rows then return false end
    local L = self._layout
    if not L then return false end
    -- 0.6.298（M1）：只测不改。XREAD_PERF=1 时打一行——这一轮看了几行、重建了几个行组件、
    -- 重建共花多少 ms、脏区多大。用来判断「只换色不重建」到底值不值，不靠猜。
    local perf_on = Perf.on()
    if perf_on then Perf.begin("catalog_refresh") end
    local n_rebuild, ms_rebuild = 0, 0
    local dirty = false
    local min_y, max_y = math.huge, 0
    for idx, row in ipairs(self._chapter_rows) do
        local bi = row.chapter_index
        if not bi then return false end
        -- 0.6.299：优先用签名那份快照；没有（外部直接调）才回退到 cache_fn。
        -- 0.7.17：快照存在时 nil 就是结论（「本行没缓存」），不能再 `or` 去现场重算。
        -- Lua 表里 nil 与「无此键」不可区分，原来的 or 链让未缓存行（一屏多数）每拍
        -- 都重跑 cache_fn/io.open，0.6.299 的「一屏只算一次」在刷新路径上等于没落地。
        local state
        if self._cache_states then
            state = self._cache_states[bi]
        else
            state = self.cache_fn(bi, self._book_is_comic) or nil
        end
        local changed
        if perf_on then
            local t0 = Perf.now_ms()
            changed = row:refreshCacheState(state)
            ms_rebuild = ms_rebuild + (Perf.now_ms() - t0)
        else
            changed = row:refreshCacheState(state)
        end
        if changed then
            n_rebuild = n_rebuild + 1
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
    Repaint.setDirty(self, function() return Repaint.catalog_mode(), region end)
    if perf_on then
        Perf.finish("catalog_refresh", string.format(
            "rows=%d changed=%d rebuild_ms=%.1f region=%dx%d",
            #self._chapter_rows, n_rebuild, ms_rebuild, region.w, region.h))
    end
    return true
end
-- 0.7.89：页面/倒序切换原地更新右侧列表与底栏页码，不再关闭重开整页。
-- 左栏封面/书名/作者/已读、右上标题条与中缝保持原控件和原像素，只把右侧列表区域
-- 按一整块标脏（e-ink 区域 full 刷），彻底避免翻目录页时整屏重建黑闪/残影。
function CatalogView:_fillPageRows()
    local chapters = self.chapters or {}
    local L = self._layout
    local page_size = self._page_size or (L and L.page_size) or 12
    local page_count = math.max(1, math.ceil(#chapters / page_size))
    local page = math.max(1, math.min(tonumber(self.page) or 1, page_count))
    self.page, self.page_count = page, page_count
    local order = (self.order == "desc") and "desc" or "asc"
    self.order = order
    local first = (page - 1) * page_size + 1
    local last = math.min(#chapters, first + page_size - 1)
    local chapter_rows = {}
    local chapter_count = #chapters
    local dur = tonumber(self.dur_index) or 0
    local selected = self.selected_index
    local grid = self._grid
    if not (grid and L) then return false end
    for i = #grid, 1, -1 do grid[i] = nil end
    local function bookIndex(pos)
        if order == "desc" then return chapter_count - pos + 1 end
        return pos
    end
    local pos = first
    while pos <= last do
        local bi = bookIndex(pos)
        local ch = chapters[bi] or {}
        local label = CatalogView.chapterLabel(ch.title)
        if label == "" then label = T(_("第 %1 章"), tostring(bi)) end
        local cache_state = self._cache_states and self._cache_states[bi] or nil
        local row = ChapterRow:new{
            text = label,
            width = L.cell_w,
            height = L.row_h,
            gap = L.gap,
            chapter_index = bi,
            is_current = (bi - 1 == dur),
            is_selected = (selected ~= nil and bi == selected),
            cache_state = cache_state,
            callback = function()
                self.selected_index = bi
                if self.on_select then self.on_select(bi) end
            end,
        }
        grid[#grid + 1] = row
        chapter_rows[#chapter_rows + 1] = row
        pos = pos + 1
    end
    if self._grid_filler then
        self._grid_filler.width = math.max(0, (self._list_body_h or 1) - #chapter_rows * L.row_h)
    end
    self._chapter_rows = chapter_rows
    if self._focus_rows then
        self._focus_rows[2] = chapter_rows
        self.layout = self._focus_rows
    end
    if self._page_info_text then
        self._page_info_text:setText(T(_("%1 / %2"), tostring(page), tostring(page_count)))
    end
    if self._page_buttons then
        local can_prev, can_next = page > 1, page < page_count
        local prev_btn, next_btn = self._page_buttons[1], self._page_buttons[2]
        for _, item in ipairs({ { prev_btn, can_prev }, { next_btn, can_next } }) do
            local btn, ok = item[1], item[2]
            if btn then
                if btn.enableDisable then btn:enableDisable(ok) end
                if btn.state ~= nil then btn.state = ok and "normal" or "disabled" end
            end
        end
        if self._footer_arrow_regions then
            if self._footer_can_prev ~= nil and self._footer_can_prev ~= can_prev
                and self._footer_arrow_regions[1] then
                Repaint.setDirty(self, "ui", self._footer_arrow_regions[1])
            end
            if self._footer_can_next ~= nil and self._footer_can_next ~= can_next
                and self._footer_arrow_regions[2] then
                Repaint.setDirty(self, "ui", self._footer_arrow_regions[2])
            end
        end
        self._footer_can_prev, self._footer_can_next = can_prev, can_next
    end
    if self._order_btn and type(self._order_btn.setText) == "function" then
        local label = (order == "desc") and _("正序") or _("倒序")
        if self._order_btn.text ~= label then self._order_btn:setText(label) end
    end
    return true
end
function CatalogView:setPage(new_page, new_order)
    if self._closed then return false end
    local L = self._layout
    if not (L and self._grid) then return false end
    local chapters = self.chapters or {}
    local page_size = self._page_size or L.page_size or 12
    local page_count = math.max(1, math.ceil(#chapters / page_size))
    local page = math.max(1, math.min(tonumber(new_page) or self.page or 1, page_count))
    local order = (new_order == "desc") and "desc" or "asc"
    if page == self.page and order == self.order and self._chapter_rows and #self._chapter_rows > 0 then
        return true
    end
    local old_page = self.page
    self.page, self.order = page, order
    if self.cache_fn then
        self._cache_sig = self:_cacheSignature()
    end
    self._cache_idle = 0
    if not self:_fillPageRows() then return false end
    local list_gap = self._list_top_gap or scaled(4)
    local header_h = self._header_actual_h or L.right_header_h
    local list_top = self._list_top_y or (L.header_h + header_h + 1 + list_gap)
    local list_region = Geom:new{
        x = L.left_w + L.divider, y = list_top, w = L.right_w,
        h = self._list_body_h or math.max(1, L.page_size * L.row_h),
    }
    Repaint.setDirty(self, function() return Repaint.catalog_mode(), list_region end)
    if self.page ~= old_page and self._footer_info_region then
        Repaint.setDirty(self, "ui", self._footer_info_region)
    end
    return true
end
function CatalogView:_scheduleCacheTick()
    self._cache_tick_key = self._cache_tick_key or ("catalog.cache_tick." .. tostring(self))
    -- 0.6.300：静止越久、间隔越宽（2s → 4s），但累计静止时间仍以 160s 为上限。
    local interval_this = CacheTick.interval(self._cache_idle or 0)
    Timer.after(self._cache_tick_key, interval_this, function()
        if self._closed then return end
        local sig = self:_cacheSignature()
        if sig ~= self._cache_sig then
            self._cache_sig = sig
            -- 0.7.18（P2）：有变化就把静止计时归零（cache_tick 注释约定）。
            -- 否则静止接近 160s 时来一次「正在下→已缓存」，下一拍就自停，
            -- 灰底可能永远停在「正在下」。
            self._cache_idle = 0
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
        -- 0.6.300：按「秒」累计静止时长（间隔会变，不能数拍）。
        self._cache_idle = (self._cache_idle or 0) + interval_this
        if CacheTick.should_stop(self._cache_idle) then return end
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
    local ok = self:setPage(new_page, self.order)
    if not ok and self.on_page_changed then self.on_page_changed(new_page) end
    return true
end
function CatalogView:onCatalogSwipe(_, ges)
    local dir = ges and ges.direction
    if dir == "west" or dir == "east" then
        if not self._closed and self.on_back then self.on_back() end
        return true
    end
    if dir ~= "north" and dir ~= "south" then return false end
    local target = (tonumber(self.page) or 1) + (dir == "north" and -1 or 1)
    if target < 1 or target > (self.page_count or 1) then return true end
    self:onPageChanged(target)
    return true
end
-- 目录页是整屏覆盖层，显式刷白，避免 e-ink 局部刷新留下文件管理器残影。
function CatalogView:paintTo(bb, x, y)
    bb:paintRect(x, y, self.dimen.w, self.dimen.h, Blitbuffer.COLOR_WHITE)
    FocusManager.paintTo(self, bb, x, y)
end
return CatalogView
