local Safe = require("xread.core.err").scope("catalogview")
local LocalUtil = require("xread.core.local_util")
local Layout = require("xread.uikit.layout")   -- 0.6.232：布局统一实现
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
    swipe_reverse = false,   -- 0.8.22：false=上划上一页/下划下一页；true=下划上一页/上划下一页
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
local ChapterRow = InputContainer:extend{
    text = nil, width = nil, height = nil, gap = 0,
    chapter_index = nil,      -- 对应 chapters 的真实下标，供局部刷新查状态
    is_current = false, is_selected = false, cache_state = nil, callback = nil,
}
-- 目录行五态高对比源色：在读/聚焦/正在下/已缓存/普通，夜间反色后层次不变，均与 0xDD 底板拉开。
function ChapterRow:colors()
    if self.is_current then
        return Blitbuffer.COLOR_GRAY_5, Blitbuffer.COLOR_WHITE, Blitbuffer.COLOR_BLACK
    end
    if self.is_selected then
        return Blitbuffer.COLOR_GRAY_9, Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_GRAY_3
    end
    if self.cache_state == "active" then
        return Blitbuffer.COLOR_GRAY_7, Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_GRAY_2
    end
    if self.cache_state == "cached" then
        return Blitbuffer.COLOR_GRAY_B, Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_GRAY_7
    end
    return Blitbuffer.COLOR_WHITE, Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_GRAY_9
end
-- 状态变化时就地重建行内容（供局部刷新调用，避免整页重建黑闪）。 只重建 widget 树，不改 dimen/ges_events，所以不影响焦点与点击。
function ChapterRow:rebuild()
    local pad = scaled(12)
    local bg, fg, border = self:colors()
    local is_cur, is_focus = self.is_current, self.is_selected
    local is_active = (not is_cur and not is_focus) and self.cache_state == "active"
    local is_cached = (not is_cur and not is_focus) and self.cache_state == "cached"
    local box_w = math.max(scaled(20), self.width)
    local box_h = math.max(scaled(20), self.height - self.gap)
    local no_text, title_text = ChapterNo.split(self.text)
    if title_text == "" then title_text = no_text end
    -- 章节号：当前章放大；四种状态各用本态前景色（当前白字，其余黑字），普通章号加深到 0x44。
    local no_face = Font:getFace("tfont", scaled(is_cur and 17 or 14))
    local title_face = Font:getFace("cfont", scaled(15))
    local no_fg = (is_cur or is_focus or is_active or is_cached) and fg or Blitbuffer.COLOR_GRAY_4
    -- 状态用底色 + 边框 + 字重区分：当前/聚焦/下载中粗体，已缓存常规字重。
    local emphasis = is_cur or is_focus or is_active
    -- 右侧标记：只有当前章「在读」；聚焦/active/cached 无标签。
    local mark_text = is_cur and _("在读") or nil
    -- 章节号不设 max_width，取自然宽度，保证「第121章」完整显示。
    local no_widget = TextWidget:new{
        text = no_text, face = no_face, bold = emphasis, fgcolor = no_fg,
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
    local title_max = box_w - 2 - 2 * pad - no_w - mark_w - gap_no_title - gap_title_mark
    local title_widget = TextWidget:new{
        text = title_text, face = title_face,
        bold = emphasis, fgcolor = fg,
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
        bordersize = 1, color = border, radius = scaled(6),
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
    -- 普通章聚焦时切到独立聚焦态（0x99 底 + 0x33 边框）；在读/已选/下载中/已缓存保持自身状态。
    local special = self.is_current or self.is_selected
        or self.cache_state == "active" or self.cache_state == "cached"
    if not special then
        self.frame.background = Blitbuffer.COLOR_GRAY_9
        self.frame.color = Blitbuffer.COLOR_GRAY_3
        UIManager:setDirty(self, "ui")
    end
    return true
end
function ChapterRow:onUnfocus()
    local bg, _, border = self:colors()
    self.frame.background = bg
    self.frame.color = border
    UIManager:setDirty(self, "ui")
    return true
end
function CatalogView.computeLayout()
    -- 0.6.232：实现在 xread/uikit/layout.lua（Layout.catalog），这里只保留入口。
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
    -- 右上「共 N 章」计数：真机反馈灰色偏浅，统一纯黑。
    -- 0.6.297：页头总数与左栏/页尾同口径——最后一条的编号（无编号条目不计），
    -- 解析不到才回退后端 totalChapterNum。
    local total_chapters = CatalogView.totalNo(chapters, tonumber(self.book.totalChapterNum) or #chapters)
    -- 0.6.298：漫画判定是「整本书」的量，一屏 12 行结果恒定。这里算一次存到视图上，
    local count_widget = TextWidget:new{
        text = CatalogView.countLabel(total_chapters, is_comic),
        face = Font:getFace("cfont", scaled(12)),
        fgcolor = Blitbuffer.COLOR_BLACK,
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
                    fgcolor = Blitbuffer.COLOR_DARK_GRAY,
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
    local author_name = tostring(self.book.author or "")
    if author_name == "" then author_name = "—" end
    local author_widget = TextWidget:new{
        text = author_name,
        face = Font:getFace("cfont", scaled(13)),
        fgcolor = Blitbuffer.COLOR_BLACK,
        max_width = inner_left_w,
    }
    local total = tonumber(self.book.totalChapterNum) or #chapters
    local dur = tonumber(self.dur_index) or 0
    local dur_read, dur_total = CatalogView.chapterPos(chapters, dur + 1, total)
    local progress_widget = TextWidget:new{
        text = T(_("已读 %1/%2"), tostring(dur_read), tostring(dur_total)),
        face = Font:getFace("cfont", scaled(12)),
        fgcolor = Blitbuffer.COLOR_BLACK,
        max_width = inner_left_w,
    }
    local btn_w = inner_left_w
    local btn_h = scaled(36)
    local back_label = self.back_label or _("书架")
    local half_btn_w = math.max(scaled(40), math.floor((btn_w - scaled(10)) / 2))
    local back_btn = flat_button{
        text = back_label, width = half_btn_w, height = btn_h,
        text_font_size = scaled(15), bordersize = 1, radius = scaled(6),
        callback = function() if self.on_back then self.on_back() end end,
    }
    local order_btn = flat_button{
        text = (self.order == "desc") and _("正序") or _("倒序"),
        width = btn_w - half_btn_w - scaled(10), height = btn_h,
        text_font_size = scaled(15), bordersize = 1, radius = scaled(6),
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
    local left = CenterContainer:new{
        dimen = Geom:new{ w = L.left_w, h = L.body_h },
        left_frame,
    }
    local divider_widget = LineWidget:new{
        dimen = Geom:new{ w = 1, h = L.body_h }, background = Blitbuffer.COLOR_BLACK,
    }
    local chapter_rows = {}
    local chapter_count = #chapters
    local order = (self.order == "desc") and "desc" or "asc"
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
        local label = CatalogView.chapterLabel(ch.title)
        if label == "" then label = T(_("第 %1 章"), tostring(bi)) end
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
                self.selected_index = bi
                if self.on_select then self.on_select(bi) end
            end,
        }
        grid[#grid + 1] = row
        chapter_rows[#chapter_rows + 1] = row
        pos = pos + 1
    end
    self._list_top_gap, self._list_body_h, self._header_actual_h = list_top_gap, list_body_h, header_actual_h
    local grid_filler = math.max(0, list_body_h - #chapter_rows * L.row_h)
    local grid_filler_span = VerticalSpan:new{ width = grid_filler }
    self._grid_filler = grid_filler_span
    local right = FrameContainer:new{
        bordersize = 0, padding = 0, margin = 0,
        background = Blitbuffer.COLOR_GRAY_D,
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
    local footer_bar = Pager.footer(L.screen_w, L.footer_h, self.page, page_count,
        function(delta)
            if self._closed then return end
            self:onPageChanged(self.page + delta)
        end,
        { can_prev = self.page > 1, can_next = self.page < page_count, page_big = true })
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
    self._layout = L
    self._chapter_rows = chapter_rows
    self._list_x = L.left_w + L.divider
    self._list_top_y = list_top_y
    self._swipe_region = Geom:new{ x = self._list_x, y = L.header_h, w = L.right_w, h = L.body_h }
    self.ges_events = {
        CatalogSwipe = { GestureRange:new{ ges = "swipe", range = self._swipe_region } },
    }
    if self.cache_fn then
        self._cache_idle = 0
        self:_scheduleCacheTick()
    end
    Perf.finish("catalog_build", "rows=" .. tostring(self._page_size or 0))
end
function CatalogView:_cacheSignature()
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
function CatalogView:_refreshCacheRows()
    if not self.cache_fn or not self._chapter_rows then return false end
    local L = self._layout
    if not L then return false end
    local perf_on = Perf.on()
    if perf_on then Perf.begin("catalog_refresh") end
    local n_rebuild, ms_rebuild = 0, 0
    local dirty = false
    local min_y, max_y = math.huge, 0
    for idx, row in ipairs(self._chapter_rows) do
        local bi = row.chapter_index
        if not bi then return false end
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
            local y = self._list_top_y + (idx - 1) * L.row_h
            min_y = math.min(min_y, y)
            max_y = math.max(max_y, y + L.row_h)
        end
    end
    if not dirty then return true end  -- 状态没变（签名误报），无需刷
    local region = Geom:new{
        x = self._list_x, y = math.max(0, min_y - L.gap),
        w = L.right_w, h = math.max(1, (max_y - min_y) + 2 * L.gap),
    }
    Repaint.setDirty(self, function() return Repaint.catalog_mode(), region end)
    if perf_on then
        Perf.finish("catalog_refresh", string.format(
            "rows=%d changed=%d rebuild_ms=%.1f region=%dx%d",
            #self._chapter_rows, n_rebuild, ms_rebuild, region.w, region.h))
    end
    return true
end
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
    local interval_this = CacheTick.interval(self._cache_idle or 0)
    Timer.after(self._cache_tick_key, interval_this, function()
        if self._closed then return end
        local sig = self:_cacheSignature()
        if sig ~= self._cache_sig then
            self._cache_sig = sig
            self._cache_idle = 0
            if not self:_refreshCacheRows() then
                local cb = self.on_cache_changed
                if cb then Safe.safe(cb, self.page) end
            end
            if self._closed then return end
            self:_scheduleCacheTick()
            return
        end
        self._cache_idle = (self._cache_idle or 0) + interval_this
        if CacheTick.should_stop(self._cache_idle) then return end
        self:_scheduleCacheTick()
    end)
end
function CatalogView:onCloseWidget()
    self._closed = true
    if self._cache_tick_key then Timer.cancel(self._cache_tick_key) end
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
    local step = (dir == "north") and -1 or 1
    if self.swipe_reverse == true then step = -step end
    local target = (tonumber(self.page) or 1) + step
    if target < 1 or target > (self.page_count or 1) then return true end
    self:onPageChanged(target)
    return true
end
function CatalogView:paintTo(bb, x, y)
    bb:paintRect(x, y, self.dimen.w, self.dimen.h, Blitbuffer.COLOR_WHITE)
    FocusManager.paintTo(self, bb, x, y)
end
return CatalogView
