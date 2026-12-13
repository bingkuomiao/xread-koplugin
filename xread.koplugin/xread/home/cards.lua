local Autotest = require("xread.autotest")
local Blitbuffer = require("ffi/blitbuffer")
local _ = require("gettext")
local T = require("ffi/util").template
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local LeftContainer = require("ui/widget/container/leftcontainer")
local LineWidget = require("ui/widget/linewidget")
local OverlapGroup = require("ui/widget/overlapgroup")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local U = require("xread.miui.util")
local ShelfProgress = require("xread.miui.shelf_progress")
local UiScale = require("xread.miui.ui_scale")
local Tokens = require("xread.miui.tokens")
local Ui = require("xread.miui.ui_components")
local Prims = require("xread.miui.ui_primitives")
local Perf = require("xread.perf")
local Err = require("xread.err")

-- 0.6.282：首页卡片构建器（从 miui/home_view.lua 原样搬出，行为不变）。
-- 只做「给定数据 + 尺寸 -> widget」，不碰 HomeWidget 的实例状态。
-- 0.6.256：本文件不再用裸 pcall，统一走 guard（Err.safe 的薄封装，语义与 pcall 一致：
-- 成功原样透传返回值，失败返回 false, err_id 并写一行 [ERR]）
local function guard(fn, ...)
    return Err.safe("home_view", "home_view.guard", nil, fn, ...)
end

-- 0.6.265（#16）：简介字段名各源不统一，按优先级取第一个非空字符串。
local INTRO_KEYS = { "description", "intro", "summary", "desc", "introduction", "bookIntro", "abstract" }
local function intro_of(book)
    for _, k in ipairs(INTRO_KEYS) do
        local v = type(book) == "table" and book[k] or nil
        if type(v) == "string" and v ~= "" then return U.intro_text(v) end
    end
    return ""
end

local Screen = Device.screen

-- 与目录页 toc-kit 一致的 E-Ink 灰度语义：只写白天源色，夜间靠系统整屏反色。
-- 三态靠「明度 + 结构指示 + 字重」区分，不用色块/动画。
-- 注：0xCC 在 KOReader 是 COLOR_LIGHT_GRAY（不存在 COLOR_GRAY_C）；0x44 为 COLOR_GRAY_4。
local INK = {
    current   = Blitbuffer.COLOR_GRAY_4,      -- 当前/填充：深灰，避开纯黑拖影
    on_current= Blitbuffer.COLOR_WHITE,       -- 当前项上的字/指示条
    loading   = Blitbuffer.COLOR_LIGHT_GRAY,  -- 加载/轨道：中灰 #CCC
    on_loading= Blitbuffer.COLOR_GRAY_2,      -- 加载项文字：高对比
    muted     = Blitbuffer.COLOR_DARK_GRAY,   -- 辅助信息
    border    = Blitbuffer.COLOR_GRAY_D,      -- 常规边框
    border_strong = Blitbuffer.COLOR_GRAY_6,  -- 强边框/分隔线
    gap       = Blitbuffer.COLOR_GRAY_E,      -- 间隙
}

local OffsetContainer = Prims.OffsetContainer
local RoundedImageContainer = Prims.RoundedImage
local fixed_frame = Prims.frame

local function background(width, height)
    return fixed_frame(width, height, {background = Blitbuffer.COLOR_WHITE})
end

-- 卡片统一 0.2s 防抖：首页卡片是「点一下开书」，误触代价太大
local function tappable(width, height, child, callback, hold_callback)
    return Prims.tappable(width, height, child, callback, hold_callback, {debounce = .20})
end

local function text_button(text, width, height, callback, options)
    options = options or {}
    -- 0.6.201：走 Prims.button，按下/禁用/加载三态由 tokens + states 统一着色。
    -- callback=nil（翻页到头）时自动进入 disabled，不再看起来可点。
    return Prims.button(tostring(text or ""), width, height, callback, {
        kind = options.kind or (options.borderless and "ghost" or "secondary"),
        state = options.state,
        face = options.face or Tokens.tf(options.role or "button.label"),
        bordersize = options.borderless and 0 or UiScale.line("thin"),
        radius = Tokens.rd("sm", 4, 12),
        mode = options.mode,
    })
end

-- 0.6.279：封面图实现收敛到 Prims.cover（书架格子共用同一条）。
local function image_widget(path, width, height, ink_boost)
    return Prims.cover(path, width, height, { ink_boost = ink_boost })
end

local function placeholder(width, height, title, author, top_inset)
    title = U.trim(tostring(title or "未命名"))
    author = U.trim(tostring(author or ""))
    if title == "" then title = "未命名" end
    local pad = UiScale.dp(3, 2, 5)
    -- 有进度/已读徽标时把文字区整体下移，否则长书名会直接压在百分比上
    local reserve = math.max(0, tonumber(top_inset) or 0)
    local content_w = math.max(1, width - pad * 2)
    local content_h = math.max(1, height - pad * 2 - reserve)
    local title_h = math.max(1, math.floor(content_h * (author ~= "" and .58 or .78)))
    local author_h = math.max(1, content_h - title_h)
    local body = VerticalGroup:new{align = "center"}
    if reserve > 0 then
        body[#body + 1] = VerticalSpan:new{width = reserve}
    end
    -- 0.6.290：单行短文本不用 TextBoxWidget（多行排版 + 溢出省略整条路径）。
    -- 书架格子同病同治，16 张卡片实测从 68ms 降到 24ms；这里首页 8 张同规格。
    body[#body + 1] = Ui.text(U.utf8_truncate(title, 24, "…"),
        math.max(1, content_w - UiScale.dp(4, 3, 7)), title_h, Tokens.tf("list.title"),
        { bold = true })
    if author ~= "" then
        body[#body + 1] = Ui.text(U.utf8_truncate(author, 18, "…"),
            math.max(1, content_w - UiScale.dp(4, 3, 7)), author_h,
            Tokens.tf("list.author"), { fgcolor = Blitbuffer.COLOR_BLACK })
    end
    return fixed_frame(width, height, {
        bordersize = UiScale.line("thin"),
        radius = Tokens.rd("sm", 4, 12),
        padding = pad,
        background = Blitbuffer.COLOR_WHITE,
        color = Blitbuffer.COLOR_GRAY,
    }, body)
end

local function solid_bar(width, height, color)
    return fixed_frame(width, height, {background = color or Blitbuffer.COLOR_BLACK})
end

local function progress_bar(width, height, progress)
    progress = math.max(0, math.min(1, tonumber(progress) or 0))
    local filled = math.floor(width * progress + .5)
    local rest = math.max(0, width - filled)
    local row = HorizontalGroup:new{align = "center"}
    -- toc-kit：浅灰轨(#CCC) + 深灰填充(#444)，静态无动画；避开纯黑拖影。
    if filled > 0 then table.insert(row, solid_bar(filled, height, INK.current)) end
    if rest > 0 then table.insert(row, solid_bar(rest, height, INK.loading)) end
    return row
end

local function section_header(title, width, height, on_more, on_source, filter_label, on_title, count)
    local right_w = on_more and math.max(UiScale.dp(68, 58, 92), math.floor(width * .14)) or 0
    local gap = on_more and UiScale.dp(4, 3, 7) or 0
    local left_w = math.max(1, width - right_w - gap)
    local label = tostring(title or "") .. (on_source and " ▾" or "")
    -- toc-kit 目录头语义：标题浓墨 + 「共 N 本」muted 展示数字（cfont）。
    local left_inner = HorizontalGroup:new{align = "center", TextWidget:new{
        text=label, face=Tokens.tf("grid.title"), bold=true,
    }}
    local n = tonumber(count)
    if n and n > 0 then
        left_inner[#left_inner + 1] = HorizontalSpan:new{width = UiScale.dp(7, 5, 10)}
        left_inner[#left_inner + 1] = TextWidget:new{
            text = T(_("共 %1 本"), tostring(math.floor(n))),
            face = Tokens.tf("list.meta"), fgcolor = INK.muted,
        }
    end
    local left_text = fixed_frame(left_w, height, {bordersize=0, background=Blitbuffer.COLOR_WHITE},
        LeftContainer:new{dimen=Geom:new{w=left_w,h=height}, left_inner})
    local row = HorizontalGroup:new{align = "center"}
    -- 标题可点：优先 on_title（进书架页），否则沿用 on_source（切换书源）。
    local left_cb = on_title or on_source
    if left_cb then row[#row + 1] = tappable(left_w, height, left_text, left_cb)
    else row[#row + 1] = left_text end
    if on_more then
        row[#row + 1] = HorizontalSpan:new{width=gap}
        row[#row + 1] = tappable(right_w, height,
            fixed_frame(right_w, height, {bordersize=0, background=Blitbuffer.COLOR_WHITE},
                Ui.text(tostring(filter_label or "筛选"),right_w,height,Tokens.tf("filter.label"),{bold=true})), on_more)
    end
    -- 去掉底部分隔线：标题区只保留文字，不再叠加细线。
    return row
end

local function notice_strip(item, width, height)
    local pad = UiScale.dp(6, 5, 10)
    local progress_w = item.progress and math.max(92, math.floor(width * .20)) or 0
    local detail_w = math.max(1, width - progress_w - pad * 3)
    local text = tostring(item.title or "")
    if item.detail and tostring(item.detail) ~= "" then
        text = text .. "　" .. tostring(item.detail)
    end
    local row = HorizontalGroup:new{
        align = "center",
        LeftContainer:new{dimen = Geom:new{w = detail_w, h = height - pad * 2}, TextBoxWidget:new{
            text = text,
            face = Tokens.tf("chip.label"),
            bold = true,
            width = detail_w,
            height = height - pad * 2,
            height_adjust = false,
            height_overflow_show_ellipsis = true,
            fgcolor = Blitbuffer.COLOR_BLACK,
        }},
    }
    if progress_w > 0 then
        table.insert(row, HorizontalSpan:new{width = pad})
        table.insert(row, progress_bar(progress_w, UiScale.dp(3, 2, 5), item.progress))
    end
    return tappable(width, height, fixed_frame(width, height, {
        bordersize = item.important == true and UiScale.line("thick") or UiScale.line("thin"),
        padding = pad,
        background = Blitbuffer.COLOR_WHITE,
    }, row), item.on_tap)
end

local function home_card_outer_inset()
    return math.max(1, UiScale.dp(2, 2, 3))
end

local function hero_card(book, width, height, callback, compact, hold_callback, shelf_cover_w, shelf_cover_h, show_cover)
    local frame_inset = home_card_outer_inset()
    local frame_w = math.max(1, width - frame_inset * 2)
    local frame_h = math.max(1, height - frame_inset * 2)
    local mini = width < Screen:getWidth() * .62
    local pad = math.max(UiScale.dp(7, 6, 12), math.min(UiScale.dp(11, 9, 16), math.floor(math.min(frame_w, frame_h) * .027)))
    local inner_w = math.max(1, frame_w - pad * 2)
    local inner_h = math.max(1, frame_h - pad * 2)

    -- beta.24: the title owns a real two-line slot and the recent-reading
    -- cover uses the visible shelf cover as its minimum target.  This avoids
    -- the old situation where the hero cover could still look smaller than a
    -- normal bookshelf cover on some Kindle geometries.
    local section_gap = UiScale.dp(4, 3, 6)
    local title_face = Tokens.tf(mini and "hero.title_mini"
        or (compact and "hero.title_compact" or "hero.title"))
    local title_line_h = UiScale.dp(22, 19, 30)
    if title_face and title_face.ftsize and type(title_face.ftsize.getHeightAndAscender) == "function" then
        local ok, fh = guard(title_face.ftsize.getHeightAndAscender, title_face.ftsize)
        if ok and tonumber(fh) and tonumber(fh) > 0 then title_line_h = math.floor(tonumber(fh) + .5) end
    end
    local title_h = math.max(UiScale.dp(38, 34, 52), title_line_h * 2 + UiScale.dp(2, 1, 3))
    -- 卡片底部：进度条上方恢复一行「阅读进度 N%」（用户要求；图3）。
    -- 这行占用的是简介与进度条之间的空档，不动 body_h / 封面尺寸。
    local bar_track_h = math.max(UiScale.line("thick"), UiScale.dp(3, 2, 5))
    local bar_slot_h = math.max(bar_track_h, UiScale.dp(9, 8, 12))
    local bar_h = bar_slot_h + section_gap
    local progress_label_face = Tokens.tf("hero.progress")
    local progress_label_h = UiScale.dp(15, 13, 21)
    local progress_label_gap = UiScale.dp(2, 1, 3)
    local progress_label_y = math.max(0, inner_h - bar_slot_h - progress_label_h - progress_label_gap)
    -- 简介至少留三行的位置：详情行变多、字号变大之后，简介不能只剩一条缝。
    local intro_h = math.max(UiScale.dp(42, 38, 58), math.floor(inner_h * .17))
    local body_h = math.max(1, inner_h - intro_h - section_gap - bar_h)

    -- 右上角刷新按钮（替代原「历史 ›」）：热区比图标略大一点，
    -- 电子墨水屏上手指落点偏差大，26dp 常常点不中。
    local history_h = UiScale.dp(30, 26, 38)
    local history_w = book.on_refresh and UiScale.dp(32, 28, 42) or 0
    -- 顶栏（「最近阅读」+ 刷新）只有一个行高：图标和文字同高、同顶线，
    -- 原来图标用 30dp 的整块高度、文字垂直居中，视觉上一高一低对不齐。
    local head_row_h = math.max(UiScale.dp(19, 17, 26), math.min(history_h, UiScale.dp(24, 22, 32)))
    local header_h = head_row_h
    -- 行高提前算：封面顶边要和书名首行对齐，必须先知道顶栏 / 书名起点。
    local line_h = math.max(UiScale.dp(15, 13, 20), math.floor(body_h * .088))
    local title_y = header_h + math.max(1, math.floor(line_h * .12))
    -- 封面上移：顶边对齐书名首行（原来在 body_h 里垂直居中，比书名低半行）。
    local cover_top = math.max(0, math.min(title_y, body_h - 1))

    local baseline_h = math.max(0, tonumber(shelf_cover_h) or 0)
    local baseline_w = math.max(0, tonumber(shelf_cover_w) or 0)
    local minimum_h = UiScale.dp(mini and 126 or 136, mini and 108 or 116, mini and 184 or 198)
    -- 最近阅读封面占比：在书架基准之上适度放大，让封面更醒目、右侧信息区收窄。
    -- 放大系数同时抬高高宽目标，仍以 body_h 余量为硬上限、保持 .715 比例不拉伸。
    local cover_gain = 1.18
    local desired_h = math.max(minimum_h, math.floor(baseline_h * cover_gain))
    local cover_h = math.min(math.max(1, body_h - cover_top), desired_h)
    local width_cap = math.max(1, math.floor(inner_w * (mini and .58 or .54)))
    local desired_w = math.max(math.floor(baseline_w * cover_gain), math.floor(cover_h * .715))
    local cover_w = math.min(width_cap, desired_w)
    -- Keep the same cover-box aspect rule as the shelf.  If width is the
    -- limiting factor, shrink height rather than squeezing the artwork.
    if cover_w < math.floor(cover_h * .715) then
        cover_h = math.min(math.max(1, body_h - cover_top), math.max(1, math.floor(cover_w / .715)))
    else
        cover_w = math.min(width_cap, math.max(1, math.floor(cover_h * .715)))
    end
    local cover
    local gap = math.max(UiScale.dp(8, 6, 13), math.floor(width * .018))
    if show_cover==false then
        cover_w=0
        cover_h=0
        gap=0
    else
        cover=image_widget(book.home_cover_path or book.cover_path, cover_w, cover_h, .05)
            or placeholder(cover_w, cover_h, book.title, book.author)
    end
    local text_w = math.max(1, inner_w - cover_w - gap)

    local author = U.trim(tostring(book.author or ""))
    local category = U.trim(tostring(book.category or ""))
    local publisher = U.trim(tostring(book.publisher or ""))
    local published_date = U.trim(tostring(book.published_date or book.publishTime or ""))
    local published_number = tonumber(published_date)
    if published_number and published_number > 1000000000 then
        if published_number > 100000000000 then published_number = published_number / 1000 end
        local ok, year = guard(os.date, "%Y", published_number)
        published_date = ok and tostring(year or "") or ""
    elseif published_date ~= "" then
        published_date = U.utf8_truncate(published_date, 16, "…")
    end

    local source_line
    local unified_source = tostring(book.unified_source or book.external_source or book.source or "")
    if unified_source == "fanqie" then
        source_line = "番茄小说"
    elseif unified_source == "zlibrary" or unified_source == "z-lib" then
        source_line = "Z-Library"
    elseif unified_source == "wechat_mp" or unified_source == "wechat_mp_article"
        or unified_source == "mp" or unified_source == "mp_article" then
        source_line = "公众号"
    elseif unified_source == "local" or book.local_file == true then
        source_line = "本地书"
    else
        source_line = "微信读书"
    end

    -- 封面右侧信息，按参考图自上而下分行：
    --   作者 / 来源 / 最新 · 最新章节 / 阅读至 N% / 上次读到第 X 章 · 共 N 章
    -- 简介移到卡片底部（原来书名标题的位置），横贯全宽。
    local intro_text = intro_of(book)
    if intro_text == "" then intro_text = "暂无简介" end
    local progress_line = U.trim(tostring(book.progress_line or ""))

    local info_h = body_h
    -- 行距回到紧凑档：0.6.36 把行距放到 0.26 行高后，五行详情加书名会一路
    -- 顶到封面下边缘以外（用户反馈「间距又过大」）。字号保留比 0.6.35 略大一档，
    -- 行距收回 0.12，信息块整体落在封面高度范围内。
    -- line_h / header_h / title_y / cover_top 已在封面计算前定好（封面要与书名对齐）。
    local meta_gap = math.max(1, math.floor(line_h * .12))
    -- 顶栏一行：左边「最近阅读」标签，右边刷新图标（参考图就是这个排法）。
    -- 书名不再和图标抢同一行：图标行独占，书名从它下面一行开始并用满 text_w。
    -- 原来书名只拿到 text_w - history_w，像「三国之蜀汉我做主」这种 8 字书名
    -- 会被挤成「三国之蜀汉我做」+「主」，第二行只剩一个字。
    local title_w = math.max(1, text_w)
    local info = OverlapGroup:new{dimen = Geom:new{w = text_w, h = info_h}, allow_mirroring = false}
    local function info_line(text, y, bold)
        if text == "" then return end
        info[#info + 1] = OffsetContainer:new{x_off = 0, y_off = y, TextBoxWidget:new{
            text = text,
            face = Tokens.tf(mini and "hero.info_mini" or "hero.info"),
            bold = bold == true,
            width = text_w, height = line_h, height_adjust = false,
            height_overflow_show_ellipsis = true, fgcolor = Blitbuffer.COLOR_BLACK,
        }}
    end
    -- 「最近阅读」标签：和右上角刷新按钮同一行、同一行高，横坐标 0 与封面左边缘对齐。
    -- 用黑色（灰色在电子墨水屏上发虚），字号比详情小一号不抢戏。
    local label_h = head_row_h
    local recent_label_y = 0
    local recent_label
    if history_w > 0 then
        -- toc-kit「当前项」语义：左侧深灰指示条 + muted 眉标（已去掉「在读」描边徽章）。
        -- 结构指示而非色块强调；静态无动画。
        local label_w = math.max(1, text_w - history_w)
        local mark_w = UiScale.dp(3, 2, 4)
        local gap = UiScale.dp(4, 3, 6)
        local eyebrow_face = Tokens.tf(mini and "hero.eyebrow_mini" or "hero.eyebrow")
        local text_avail = math.max(1, label_w - mark_w - gap)
        local eyebrow_row = HorizontalGroup:new{align = "center"}
        -- 0.6.102：竖线指示条与「最近阅读」文字的下边缘对齐。
        -- 旧实现把竖线放进 CenterContainer 做几何居中：块高 label_h*.62（≈11.8dp）
        -- 在 label_h（≈19dp）里居中后，底部落到 ~0.8*label_h；而文字按字体 baseline
        -- 排版，墨迹底只到 ~0.5*label_h，两者下边缘差出一大截（真机约 13px）。
        -- 现在直接读文字控件算好的 baseline / line_height_px 来定位竖线，让它覆盖
        -- 文字的实际墨迹带（底 ≈ baseline + 少量 descent，高 ≈ 0.85em），
        -- 这样不同 dpi / mini 模式下竖线和文字始终上下齐平。
        local eyebrow_text = TextBoxWidget:new{
            text = "最近阅读", face = eyebrow_face, bold = true,
            width = text_avail, height = label_h, height_adjust = false,
            height_overflow_show_ellipsis = true, fgcolor = INK.muted,
        }
        local baseline_y = eyebrow_text.line_glyph_baseline or math.floor(label_h * .78)
        local em = math.floor((eyebrow_text.line_height_px or math.floor(label_h * .6)) / 1.3)
        local mark_h = math.max(UiScale.dp(8, 7, 11), math.floor(em * .85))
        local mark_top = math.max(0, math.floor(baseline_y + em * .05 - mark_h))
        eyebrow_row[#eyebrow_row + 1] = OverlapGroup:new{
            dimen = Geom:new{w = mark_w, h = label_h}, allow_mirroring = false,
            OffsetContainer:new{
                x_off = 0, y_off = mark_top,
                fixed_frame(mark_w, mark_h, { bordersize = 0, background = INK.current }),
            },
        }
        eyebrow_row[#eyebrow_row + 1] = HorizontalSpan:new{width = gap}
        eyebrow_row[#eyebrow_row + 1] = eyebrow_text
        recent_label = eyebrow_row
        if Autotest.enabled() then
            Autotest.logf("hero_recent x=0 cover_x=0 y=%d align=cover mark=1 badge=0",
                recent_label_y)
        end
    end
    -- 书名：height_adjust 让控件高度收到「实际行数」，
    -- 一格短书名后面就不会再空出一整行（用户反馈书名和详情之间空太大）。
    local title_widget = TextBoxWidget:new{
        text = tostring(book.title or "未命名"),
        face = title_face,
        bold = true,
        width = title_w, height = title_h, height_adjust = true,
        height_overflow_show_ellipsis = true, fgcolor = Blitbuffer.COLOR_BLACK,
    }
    info[#info + 1] = OffsetContainer:new{x_off = 0, y_off = title_y, title_widget}
    local title_used_h = title_h
    guard(function()
        local sz = title_widget:getSize()
        local h = sz and tonumber(sz.h)
        if h and h > 0 then title_used_h = math.min(title_h, math.floor(h)) end
    end)
    if Autotest.enabled() then
        -- 排版尺寸自检：字号/行距调过之后，靠这行数字判断简介还能放几行
        Autotest.logf("hero_geom inner_h=%d body_h=%d intro_h=%d line_h=%d title_h=%d header_h=%d bar=%d title_used=%d cover_top=%d cover_h=%d head_row=%d title_y=%d",
            inner_h, body_h, intro_h, line_h, title_h, header_h, bar_h, title_used_h or -1,
            cover_top, cover_h, head_row_h, title_y)
    end
    -- 书名与详情之间几乎不留空：书名框自身行高已经带了上下留白，
    -- 再叠一截间距就会看着「书名孤零零挂在上面」（用户反馈间距过大）。
    local intro_top = title_y + title_used_h + math.max(0, math.floor(line_h * .06))
    -- 详情五行（按参考图）：作者 / 来源（换行） / 最新·最新章节 / 阅读至 / 上次读到·共 N 章
    local author_line = U.trim(tostring(book.author_line or ""))
    local origin_line = U.trim(tostring(book.origin_line or ""))
    if author_line == "" and origin_line == "" then
        author_line = U.trim(tostring(book.meta_line or ""))
    end
    local latest_line = U.trim(tostring(book.latest_line or ""))
    local last_chap_line = U.trim(tostring(book.last_chap_line or book.last_read_text or ""))
    local rows = {
        { text = author_line, bold = true },
        { text = origin_line, bold = false },
        { text = latest_line, bold = false },
        { text = progress_line, bold = true },
        { text = last_chap_line, bold = false },
    }
    -- 详情块不要越过封面下边缘：行数多、空间紧时先压行间距（而不是让文字顶出去）。
    -- 封面底边：封面顶端对齐书名后，底边 = cover_top + cover_h（原来按居中估算）。
    local cover_bottom = (cover_h and cover_h > 0) and math.floor(cover_top + cover_h) or 0
    local row_count = 0
    for _i, row in ipairs(rows) do if row.text ~= "" then row_count = row_count + 1 end end
    if row_count > 1 and cover_bottom > intro_top then
        local rows_h = row_count * line_h + (row_count - 1) * meta_gap
        local room = cover_bottom - intro_top
        if rows_h > room then
            meta_gap = math.max(0, math.floor((room - row_count * line_h) / (row_count - 1)))
        end
    end
    local rows_bottom = intro_top
    for _i, row in ipairs(rows) do
        if row.text ~= "" then
            info_line(row.text, rows_bottom, row.bold)
            rows_bottom = rows_bottom + line_h + meta_gap
        end
    end
    rows_bottom = math.max(intro_top, rows_bottom - meta_gap)

    -- 简介起点跟着「详情最后一行」走，不跟 body_h 走：
    -- body_h 是按「书名最多两行」预留的，实际单行书名时那块空白会全堆在详情和简介之间。
    -- 同时不能压到封面（封面在 body_h 里垂直居中），所以取两者更靠下的那个。
    -- 用户要求简介和封面之间空一行：至少让出一整行高度，不再紧贴封面下沿。
    local intro_gap = math.max(section_gap, line_h)
    local intro_y = math.max(rows_bottom, cover_bottom) + intro_gap
    -- 简介高度 = 到「阅读进度」文字之前的全部剩余空间（至少保证两行）
    local intro_box_h = math.max(UiScale.dp(26, 24, 34), progress_label_y - section_gap - intro_y)
    if intro_y + intro_box_h > progress_label_y - section_gap then
        intro_box_h = math.max(1, progress_label_y - section_gap - intro_y)
    end

    -- 卡片底部的简介（横贯全宽）
    if Autotest.enabled() then
        Autotest.logf("hero_intro y=%d h=%d rows_bottom=%d cover_bottom=%d gap=%d intro_gap=%d indent=2",
            intro_y, intro_box_h, rows_bottom, cover_bottom, meta_gap, intro_gap)
    end
    local intro = TextBoxWidget:new{
        text = intro_text,
        -- 与下方「阅读进度 N%」同字号（用户要求）：原来简介小 0.2~0.8pt，
        -- 同一张卡里两段说明文字的粗细/高度都不一致。直接复用同一个 face。
        face = progress_label_face,
        width = inner_w, height = intro_box_h, height_adjust = false,
        -- 行距放宽到 0.42em（默认 0.3）：封面上移后多出的空间用来拉开简介行距，
        -- 密集中文在电子墨水屏上原来挤成一坨（用户反馈过于拥挤）。
        line_height = 0.42,
        height_overflow_show_ellipsis = true, fgcolor = Blitbuffer.COLOR_BLACK,
    }

    local body = OverlapGroup:new{dimen = Geom:new{w = inner_w, h = inner_h}, allow_mirroring = false}
    if show_cover==false then
        body[#body + 1] = CenterContainer:new{dimen=Geom:new{w=text_w,h=body_h},info}
    else
        -- 封面顶边 = 书名首行（cover_top），不再在 body_h 里垂直居中。
        local cover_slot = OverlapGroup:new{dimen = Geom:new{w = cover_w, h = body_h}, allow_mirroring = false}
        cover_slot[#cover_slot + 1] = OffsetContainer:new{x_off = 0, y_off = cover_top, cover}
        body[#body + 1] = OffsetContainer:new{x_off = 0, y_off = 0, HorizontalGroup:new{
            align = "center",
            cover_slot,
            HorizontalSpan:new{width = gap},
            CenterContainer:new{dimen = Geom:new{w = text_w, h = body_h}, info},
        }}
    end
    -- 标签最后叠加，确保它不会被封面/信息列盖住；x=0 即封面左边缘。
    if recent_label then
        body[#body + 1] = OffsetContainer:new{x_off = 0, y_off = recent_label_y, recent_label}
    end
    body[#body + 1] = OffsetContainer:new{x_off = 0, y_off = intro_y, intro}

    -- 底部阅读进度条 + 进度百分比文字
    local progress_value = tonumber(book.progress)
    if book.progress_known == false or progress_value == nil then progress_value = 0 end
    progress_value = math.max(0, math.min(100, progress_value))
    local progress_label = T(_("阅读进度 %1%"), tostring(math.floor(progress_value + .5)))
    if Autotest.enabled() then
        Autotest.logf("hero_progress text=%s y=%d", progress_label, progress_label_y)
    end
    body[#body + 1] = OffsetContainer:new{x_off = 0, y_off = progress_label_y, TextWidget:new{
        text = progress_label, face = progress_label_face,
        fgcolor = Blitbuffer.COLOR_BLACK, bold = true,
    }}
    local bar_top = math.max(0, inner_h - bar_slot_h)
    local bar_y = bar_top + math.floor((bar_slot_h - bar_track_h) / 2)
    -- toc-kit 静态进度条：浅灰轨(#CCC) + 深灰填充(#444)，避开纯黑拖影。
    body[#body + 1] = OffsetContainer:new{x_off = 0, y_off = bar_y, LineWidget:new{
        background = INK.loading, dimen = Geom:new{w = inner_w, h = bar_track_h},
    }}
    local bar_fill = math.max(0, math.min(inner_w, math.floor(inner_w * progress_value / 100 + .5)))
    if bar_fill > 0 then
        body[#body + 1] = OffsetContainer:new{x_off = 0, y_off = bar_y, LineWidget:new{
            background = INK.current, dimen = Geom:new{w = bar_fill, h = bar_track_h},
        }}
    end

    local content = OverlapGroup:new{dimen = Geom:new{w = width, h = height}, allow_mirroring = false}
    content[#content + 1] = OffsetContainer:new{
        x_off = frame_inset,
        y_off = frame_inset,
        fixed_frame(frame_w, frame_h, {
            bordersize = math.max(UiScale.line("thin"), 1),
            radius = Tokens.rd("lg", 6, 15),
            padding = pad,
            background = Blitbuffer.COLOR_WHITE,
            color = Blitbuffer.COLOR_DARK_GRAY,
        }, body),
    }

    local layers = OverlapGroup:new{dimen = Geom:new{w = width, h = height}, allow_mirroring = false}
    layers[#layers + 1] = content
    local refresh_x = frame_inset + pad + cover_w + gap + math.max(0, text_w - history_w)
    local refresh_y = frame_inset + pad
    -- 图标与「最近阅读」同顶线、同行高（head_row_h）；热区仍留高一点方便手指落点。
    local refresh_hit_h = math.max(head_row_h, UiScale.dp(26, 24, 32))
    if history_w > 0 then
        -- 只画图标，不单独注册热区：OverlapGroup 的事件按「先加先收」分发，
        -- 单独的刷新热区要么被整卡 tap 吞掉、要么把整卡的点击全抢走。
        layers[#layers + 1] = OffsetContainer:new{
            x_off = refresh_x,
            y_off = refresh_y,
            Ui.icon("↻", history_w, head_row_h, math.min(UiScale.dp(15, 12, 20), head_row_h), {
                icon_key = "refresh", fgcolor = Blitbuffer.COLOR_DARK_GRAY,
            }),
        }
    end
    -- 整卡只有一个输入所有者：落在右上角刷新区就刷新，其余区域进书。
    local function on_card_tap(anchor, gest)
        local pos = gest and gest.pos
        if book.on_refresh and pos and anchor and tonumber(anchor.x) and tonumber(anchor.y) then
            local rx, ry = anchor.x + refresh_x, anchor.y + refresh_y
            if pos.x >= rx and pos.x < rx + history_w
                and pos.y >= ry and pos.y < ry + refresh_hit_h then
                book.on_refresh()
                return
            end
        end
        if callback then callback(anchor, gest) end
    end
    layers[#layers + 1] = tappable(width, height, Widget:new{dimen = Geom:new{w = width, h = height}},
        on_card_tap, function(anchor)
            if hold_callback then hold_callback(book, anchor) end
        end)
    return layers
end

-- Use the original, full-width horizontal recent-book layout when every
-- dashboard module is hidden. It restores the pre-reading-dashboard reading
-- hierarchy without changing the compact dashboard/two-column layout.
-- Full-width recent book: the small stats share existing *internal* space.
-- No dashboard card or additional home geometry is created.
local function hero_card_classic(book, width, height, callback, hold_callback, show_cover, stats_mode,
        weread_stats, local_stats, on_weread_stats, on_local_stats)
    local frame_inset = home_card_outer_inset()
    local frame_w = math.max(1, width - frame_inset * 2)
    local frame_h = math.max(1, height - frame_inset * 2)
    local pad = math.max(UiScale.dp(7, 6, 12),
        math.min(UiScale.dp(12, 10, 18), math.floor(math.min(frame_w, frame_h) * .030)))
    local inner_w = math.max(1, frame_w - pad * 2)
    local inner_h = math.max(1, frame_h - pad * 2)
    local cover_w, cover_h, cover = 0, 0, nil
    local gap = 0
    if show_cover ~= false then
        cover_w = math.max(1, math.min(math.floor(inner_w * .255), math.floor(inner_h * .68)))
        cover_h = math.min(inner_h, math.max(1, math.floor(cover_w / .68)))
        gap = math.max(UiScale.dp(9, 7, 14), math.floor(width * .014))
        cover = image_widget(book.home_cover_path or book.cover_path, cover_w, cover_h, .05)
            or placeholder(cover_w, cover_h, book.title, book.author)
    end
    local text_x = cover_w + gap
    local text_w = math.max(1, inner_w - text_x)
    local history_w = book.on_refresh and UiScale.dp(32, 28, 42) or 0
    local title_h = math.min(math.floor(inner_h * .27), UiScale.dp(49, 43, 68))
    -- 刷新图标与热区共用同一个高度：on_card_tap 里要用它判断右上角，
    -- 之前只定义了 history_w，比较 y<history_h 时 history_h 是 nil，
    -- 一点右上角就 "compare number with nil" 报错，表现就是刷新没反应。
    local history_h = math.max(UiScale.dp(26, 23, 34), math.floor(title_h * .58))
    local title_w = math.max(1, text_w - (history_w > 0 and history_w + UiScale.dp(5, 4, 8) or 0))
    title_h = math.max(1, title_h)
    local row_h = math.max(UiScale.dp(19, 17, 28), math.min(UiScale.dp(25, 22, 35), math.floor(inner_h * .12)))
    local function clean(value) return U.trim(tostring(value or '')) end
    local author, category, publisher = clean(book.author), clean(book.category), clean(book.publisher)
    local date = clean(book.published_date or book.publishTime)
    local timestamp = tonumber(date)
    if timestamp and timestamp > 1000000000 then
        if timestamp > 100000000000 then timestamp = timestamp / 1000 end
        local ok, year = guard(os.date, '%Y', timestamp)
        date = ok and tostring(year or '') or ''
    else
        date = date:match('^(%d%d%d%d)') or U.utf8_truncate(date, 12, '…')
    end
    local source = clean(book.source_text)
    if source == '' then
        local key = tostring(book.unified_source or book.external_source or book.source or '')
        source = key == 'local' and '本地书' or '微信读书'
    end
    local meta = {}
    for _, value in ipairs({author, category}) do if value ~= '' then meta[#meta + 1] = value end end
    local published = {}
    for _, value in ipairs({source, publisher, date}) do
        if value ~= '' then published[#published + 1] = value end
    end
    local progress_num = tonumber(book.progress)
    local progress_known = book.progress_known ~= false and progress_num ~= nil
    local progress_text = progress_known and
        ('阅读至 ' .. string.format('%.1f', math.max(0, math.min(100, progress_num))):gsub('%.0$', '') .. '%')
        or '阅读进度 —'
    if clean(book.last_read_text) ~= '' then progress_text = progress_text .. ' · ' .. clean(book.last_read_text) end
    -- Book metadata and introductory prose are not interchangeable. In
    -- particular, do not display a translator/language fallback as an intro.
    -- 简介是富文本（可能带标签/实体/零宽字符），必须走 intro_text 清洗；
    -- clean() 只做 trim，直接用它会让 "&; &; &;" 原样画到首页上。
    local description = intro_of(book)
    local intro_available = description ~= ''
    if not intro_available then description = '暂无简介' end

    -- Both sources may be displayed, one may be displayed, or neither.
    -- They occupy the vacant top-right of the existing text column only.
    local show_wechat = stats_mode == 'weread' or stats_mode == 'both'
    local show_local = stats_mode == 'local' or stats_mode == 'both'
    local source_count = (show_wechat and 1 or 0) + (show_local and 1 or 0)
    -- beta.23: use slightly less width for mini-stats, while giving their
    -- two groups more *vertical* breathing room inside the existing hero.
    -- Neither value feeds home hero height or bookshelf layout calculations.
    local stats_gap = math.max(UiScale.dp(9, 8, 13), math.floor(text_w * .018))
    local stats_w = source_count > 0 and math.max(1, math.floor(text_w * .37)) or 0
    local min_stats_w = UiScale.dp(116, 104, 164)
    local min_meta_w = UiScale.dp(146, 128, 206)
    stats_w = math.min(stats_w, math.max(0, text_w - stats_gap - min_meta_w))
    local mid_h = math.min(math.max(0, inner_h - title_h),
        math.max(row_h * 3, math.floor(inner_h * (source_count > 0 and .465 or 0))))
    if source_count == 0 or stats_w < min_stats_w or mid_h < UiScale.dp(59, 52, 81) then
        source_count=0;show_wechat=false;show_local=false;stats_w=0
        mid_h=math.min(math.max(0,inner_h-title_h),row_h*3)
    end
    local meta_w = source_count > 0 and math.max(1, text_w - stats_w - stats_gap) or text_w
    -- The introduction is placed beneath both ordinary metadata and stats,
    -- with a small inset.  No extra row/card is allocated outside hero_card.
    local intro_inset = source_count > 0 and UiScale.dp(3, 2, 5) or 0
    local intro_y = math.min(inner_h,
        math.max(title_h + row_h * 3, title_h + mid_h) + intro_inset)
    local intro_h = math.max(0, inner_h - intro_y)
    local content = OverlapGroup:new{dimen=Geom:new{w=inner_w,h=inner_h},allow_mirroring=false}
    local function put(x,y,child)
        content[#content+1] = OffsetContainer:new{x_off=x,y_off=y,child}
    end
    if cover then put(0, math.max(0, math.floor((inner_h-cover_h)*.40)), cover) end
    put(text_x,0, TextBoxWidget:new{
        text=clean(book.title) ~= '' and clean(book.title) or '未命名',
        face=Tokens.tf("section.title"),bold=true,width=title_w,height=title_h,
        height_adjust=false,height_overflow_show_ellipsis=true,fgcolor=Blitbuffer.COLOR_BLACK,
    })
    if history_w > 0 then
        put(text_x+text_w-history_w,0,Ui.icon('↻',history_w,
            history_h, UiScale.dp(15,12,20),
            {icon_key='refresh',fgcolor=Blitbuffer.COLOR_DARK_GRAY}))
    end
    local info_lines={}
    for _, value in ipairs({
        U.trim(tostring(book.meta_line or '')),
        U.trim(tostring(book.progress_line or progress_text)),
        U.trim(tostring(book.source_line or '')),
        clean(book.last_read_text),
    }) do
        if value ~= '' then info_lines[#info_lines + 1] = value end
    end
    if #info_lines == 0 then
        info_lines={table.concat(meta,' · '),progress_text,table.concat(published,' · ')}
    end
    for i,value in ipairs(info_lines) do
        put(text_x,title_h+(i-1)*row_h,TextBoxWidget:new{
            text=value,face=Tokens.tf("stat.value"),bold=i==2,
            width=meta_w,height=row_h,height_adjust=false,
            height_overflow_show_ellipsis=true,fgcolor=Blitbuffer.COLOR_BLACK,
        })
    end

    local stat_hits = {}
    local function time_label(stats)
        stats=type(stats)=='table' and stats or {}
        if stats.available==false or tonumber(stats.today_seconds)==nil then return '—' end
        local seconds=math.max(0, math.floor(tonumber(stats.today_seconds) or 0))
        local hours=math.floor(seconds/3600)
        local minutes=math.floor(seconds%3600/60)
        return hours>0 and (tostring(hours)..'时'..tostring(minutes)..'分') or (tostring(minutes)..'分')
    end
    local function week_line(stats, area_w, area_h)
        stats=type(stats)=='table' and stats or {}
        local days=type(stats.daily)=='table' and stats.daily or {}
        local threshold=math.max(0, tonumber(stats.threshold) or 1)
        local label_h=math.max(1,math.floor(area_h*.43))
        local mark_h=math.max(1,area_h-label_h)
        local cell_w=math.max(1,math.floor(area_w/7))
        local labels={'一','二','三','四','五','六','日'}
        local group=OverlapGroup:new{dimen=Geom:new{w=area_w,h=area_h},allow_mirroring=false}
        for i=1,7 do
            local x=(i-1)*cell_w
            local w=(i==7) and math.max(1,area_w-x) or cell_w
            group[#group+1]=OffsetContainer:new{x_off=x,y_off=0,
                Ui.textbox(labels[i],w,label_h,Tokens.tf("calendar.weekday"),
                    {bold=true,halign='center',alignment='center'})}
            local day=days[i] or {}
            local checked=stats.available~=false and (tonumber(day.seconds) or 0)>=threshold and day.future~=true
            local diameter=math.max(3, math.min(math.floor(cell_w*.41), math.floor(mark_h*.58)))
            local circle=fixed_frame(diameter,diameter,{
                bordersize=checked and 0 or math.max(1,UiScale.line('thin')),
                padding=0,radius=math.floor(diameter/2),
                background=checked and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE,
                color=Blitbuffer.COLOR_BLACK,
            },Widget:new{dimen=Geom:new{w=1,h=1}})
            group[#group+1]=OffsetContainer:new{
                x_off=x+math.max(0,math.floor((w-diameter)/2)),
                y_off=label_h+math.max(0,math.floor((mark_h-diameter)/2)),circle}
        end
        return group
    end
    local stats_x = text_x + meta_w + stats_gap
    local stats_top_pad = source_count > 0 and UiScale.dp(2, 2, 4) or 0
    local group_gap = source_count == 2 and UiScale.dp(8, 7, 12) or 0
    local usable_stat_h = math.max(1, mid_h - 2 * stats_top_pad - group_gap)
    local group_h = math.max(1, math.floor(usable_stat_h / math.max(1, source_count)))
    -- A single source should remain a compact two-line item, not vertically
    -- stretch to fill the space intended for two separate sources.
    if source_count == 1 then
        group_h = math.min(group_h, math.max(UiScale.dp(54, 47, 74), math.floor(mid_h * .53)))
    end
    local stat_y = title_h + stats_top_pad
    if source_count == 1 then stat_y = title_h + math.max(0, math.floor((mid_h - group_h) / 2)) end
    local function add_stat(index,title,icon_key,stats,kind)
        local y = stat_y + (index-1) * (group_h + group_gap)
        local h = math.min(group_h, math.max(1, inner_h - y))
        -- Compress the title/icon footprint, not the day markers' legibility.
        local header_h = math.min(h, math.max(UiScale.dp(17, 15, 24), math.floor(h * .31)))
        local icon_w = math.min(header_h, UiScale.dp(15, 13, 21))
        put(stats_x,y,Ui.icon(icon_key,icon_w,header_h,math.max(1,icon_w-1)))
        local source_w = math.max(1,math.floor(stats_w * .63)-icon_w)
        put(stats_x+icon_w,y,Ui.text(title,source_w,header_h,Tokens.tf("stats.source"),
            {bold=true,halign='left'}))
        local right_x=stats_x+icon_w+source_w
        put(right_x,y,Ui.text(time_label(stats),math.max(1,stats_x+stats_w-right_x),header_h,
            Tokens.tf("stats.source"),{bold=true,halign='right'}))
        if h-header_h>=UiScale.dp(18,16,25) then
            local week_top = math.min(UiScale.dp(2, 2, 3), math.max(0, h-header_h-UiScale.dp(18,16,25)))
            put(stats_x,y+header_h+week_top,week_line(stats,stats_w,h-header_h-week_top))
        end
        stat_hits[#stat_hits+1]={kind=kind,x=stats_x,y=y,w=stats_w,h=h}
    end
    if source_count>0 then
        local index=0
        if show_wechat then index=index+1;add_stat(index,'微信读书','weread',weread_stats,'weread') end
        if show_local then index=index+1;add_stat(index,'本地阅读','book',local_stats,'local') end
    end

    if intro_h>0 and description~='' then
        put(text_x,intro_y,TextBoxWidget:new{
            text=description,face=Tokens.tf("stats.intro"),width=text_w,height=intro_h,
            height_adjust=false,height_overflow_show_ellipsis=true,fgcolor=Blitbuffer.COLOR_BLACK,
        })
    end
    local frame=OverlapGroup:new{dimen=Geom:new{w=width,h=height},allow_mirroring=false}
    frame[#frame+1]=OffsetContainer:new{x_off=frame_inset,y_off=frame_inset,
        fixed_frame(frame_w,frame_h,{
            bordersize=math.max(UiScale.line('thin'),1),radius=UiScale.radius(9,6,15),
            padding=pad,background=Blitbuffer.COLOR_WHITE,color=Blitbuffer.COLOR_DARK_GRAY,
        },content)}

    -- One input owner prevents nested tap/hold priority bugs on old Kindle.
    -- Rectangles are computed in the same inner coordinate system as painting.
    local function on_card_tap(anchor,gesture)
        local pos=gesture and gesture.pos
        if pos and anchor and tonumber(anchor.x) and tonumber(anchor.y)
            and tonumber(pos.x) and tonumber(pos.y) then
            local x=pos.x-anchor.x-frame_inset-pad
            local y=pos.y-anchor.y-frame_inset-pad
            if x>=0 and y>=0 and x<inner_w and y<inner_h then
                if book.on_refresh and x>=text_x+text_w-history_w and y<history_h then
                    book.on_refresh();return
                end
                if book.on_intro and intro_available and x>=text_x and y>=intro_y then
                    book.on_intro();return
                end
                for _,hit in ipairs(stat_hits) do
                    if x>=hit.x and x<hit.x+hit.w and y>=hit.y and y<hit.y+hit.h then
                        if hit.kind=='weread' and on_weread_stats then on_weread_stats();return end
                        if hit.kind=='local' and on_local_stats then on_local_stats();return end
                    end
                end
            end
        end
        if callback then callback(anchor,gesture) end
    end
    return tappable(width,height,frame,on_card_tap,
        function(anchor) if hold_callback then hold_callback(book,anchor) end end)
end

local function welcome_card(width, height, callback)
    local inset = math.max(1, UiScale.dp(2, 2, 3))
    local layers = OverlapGroup:new{dimen = Geom:new{w = width, h = height}, allow_mirroring = false}
    layers[#layers + 1] = OffsetContainer:new{
        x_off = inset, y_off = inset,
        fixed_frame(math.max(1, width - inset * 2), math.max(1, height - inset * 2), {
            bordersize = math.max(UiScale.line("thin"), 1),
            radius = Tokens.rd("lg", 6, 15),
            background = Blitbuffer.COLOR_WHITE,
        }, VerticalGroup:new{
            align = "center",
            TextWidget:new{text = "开始阅读", face = UiScale.iconFace("cfont", 18, 24), bold = true},
            VerticalSpan:new{width = UiScale.dp(7, 5, 10)},
            TextWidget:new{
                text = "从书架选择一本内容",
                face = Tokens.tf("empty.hint"),
                fgcolor = Blitbuffer.COLOR_BLACK,
            },
        }),
    }
    return tappable(width, height, layers, callback)
end

local function shelf_folder_card(folder, width, height, callback)
    -- A folder occupies exactly one normal book slot.  Its visual body uses the
    -- same cover geometry as a book, so mixed folders/books stay on one grid.
    local pad = math.max(UiScale.dp(1, 0, 2), math.floor(width * .004))
    local inner_w = math.max(1, width - pad * 2)
    local title_h = math.max(UiScale.dp(29, 25, 40), math.min(UiScale.dp(39, 32, 47), math.floor(height * .155)))
    local vgap = UiScale.dp(2, 2, 4)
    local cover_h = math.max(UiScale.dp(78, 64, 108), height - title_h - vgap)
    local cover_w = math.max(UiScale.dp(54, 46, 78), math.min(math.floor(inner_w * .995), math.floor(cover_h * .715)))
    local icon_key = folder.local_parent==true and "back" or "folder"
    local icon_size = math.max(UiScale.dp(36, 31, 52), math.min(math.floor(cover_w * .58), math.floor(cover_h * .35)))
    local cover_inset = UiScale.line("thin") + UiScale.dp(2, 1, 4)
    local icon_area_w = math.max(1, cover_w - cover_inset * 2)
    local icon_area_h = math.max(1, cover_h - cover_inset * 2)
    local cover = fixed_frame(cover_w, cover_h, {
        bordersize = UiScale.line("thin"),
        radius = UiScale.radius(7, 5, 12),
        padding = UiScale.dp(2, 1, 4),
        background = Blitbuffer.COLOR_WHITE,
        color = Blitbuffer.COLOR_GRAY,
    }, Ui.icon(icon_key, icon_area_w, icon_area_h, icon_size, {
        face = UiScale.iconFace("cfont", 28, 40),
    }))
    local body = VerticalGroup:new{
        align = "center",
        cover,
        VerticalSpan:new{width = vgap},
        TextBoxWidget:new{
            text = tostring(folder.title or "文件夹"), face = Tokens.tf("card.folder_title"), bold = true,
            width = inner_w, height = title_h, height_adjust = false,
            height_overflow_show_ellipsis = true, alignment = "center",
        },
    }
    return tappable(width, height, CenterContainer:new{dimen = Geom:new{w = width, h = height}, body}, function(anchor)
        if callback then callback(folder, anchor) end
    end)
end

local function outlined_badge_text(text, width, height, badge_face)
    local layer = OverlapGroup:new{dimen = Geom:new{w = width, h = height}, allow_mirroring = false}
    local radius = math.max(2, UiScale.dp(2, 2, 3))
    local offsets = {
        {-radius,0},{radius,0},{0,-radius},{0,radius},
        {-radius,-radius},{-radius,radius},{radius,-radius},{radius,radius},
    }
    for _, off in ipairs(offsets) do
        layer[#layer + 1] = OffsetContainer:new{
            x_off = off[1], y_off = off[2],
            CenterContainer:new{dimen = Geom:new{w = width, h = height}, TextWidget:new{
                text = text, face = badge_face, bold = true, fgcolor = Blitbuffer.COLOR_WHITE,
            }},
        }
    end
    layer[#layer + 1] = CenterContainer:new{dimen = Geom:new{w = width, h = height}, TextWidget:new{
        text = text, face = badge_face, bold = true, fgcolor = Blitbuffer.COLOR_BLACK,
    }}
    return layer
end

local function shelf_cover_target_size(width, height, oversample)
    width=math.max(1,tonumber(width) or 1)
    height=math.max(1,tonumber(height) or 1)
    local pad=math.max(UiScale.dp(1,0,2),math.floor(width*.004))
    local inner_w=math.max(1,width-pad*2)
    local title_h=math.max(UiScale.dp(29,25,40),math.min(UiScale.dp(39,32,47),math.floor(height*.155)))
    local vgap=UiScale.dp(2,2,4)
    -- Use the largest normal shelf-cover geometry. Cards with a status/progress
    -- row render a little smaller, so this remains a safe quality upper bound.
    local cover_h=math.max(UiScale.dp(78,64,108),height-title_h-vgap)
    local cover_w=math.max(UiScale.dp(54,46,78),math.min(math.floor(inner_w*.995),math.floor(cover_h*.715)))
    local scale=math.max(1.0,math.min(1.25,tonumber(oversample) or 1.12))
    return math.max(1,math.floor(cover_w*scale+.5)),math.max(1,math.floor(cover_h*scale+.5))
end

local function shelf_book_card(book, width, height, callback, hold_callback, show_cover)
    if book and (book.local_folder==true or book.kind=="folder") then
        return shelf_folder_card(book,width,height,callback)
    end
    local pad = math.max(UiScale.dp(1, 0, 2), math.floor(width * .004))
    local inner_w = math.max(1, width - pad * 2)
    local progress_known = book.progress_known~=false and tonumber(book.progress)~=nil
    local progress = progress_known and math.max(0, math.min(100, tonumber(book.progress))) or 0
    local status = U.trim(tostring(book.status_text or ""))
    local downloaded = status == "已生成" or status == "已下载" or book.generated == true
        or book.downloaded == true or tostring(book.shelf_section or "") == "generated"
        or (book.file and tostring(book.file) ~= "" and U.file_exists(tostring(book.file)))
    local reading_badge = ""
    if ShelfProgress.is_finished(book) then reading_badge = "已读完"
    elseif progress > 0 then reading_badge = tostring(math.floor(progress + .5)) .. "%" end

    local download_active = book.download_active == true
    local download_progress = math.max(0, math.min(1, tonumber(book.download_progress) or 0))
    if status == "已生成" or status == "已下载" or status == "未生成" or status == "未开始"
        or status == "已读完" or status:match("^阅读%s+%d+%%$")
        or status:match("下载中") or status:match("生成中") then
        status = ""
    end
    status = U.utf8_truncate(status, 10, "")
    local status_important = status == "失败" or status == "待修复" or status == "排队中"
        or status == "批注待修复"
    if not status_important then status = "" end

    if show_cover==false then
        -- Keep the existing grid positions and hit targets. Show information
        -- instead of a cover placeholder; never load an image in this branch.
        local inset=UiScale.dp(6,5,10)
        local content_w=math.max(1,width-inset*2)
        local content_h=math.max(1,height-inset*2)
        local book_title=U.trim(tostring(book.title or "未命名"))
        local author=U.trim(tostring(book.author or ""))
        local title_height=math.max(1,math.floor(content_h*.47))
        local author_height=math.max(1,math.floor(content_h*.24))
        local status_height=math.max(1,content_h-title_height-author_height)
        local body=VerticalGroup:new{align="center",
            Ui.textbox(book_title,content_w,title_height,Tokens.tf("card.title"),
                {bold=true,alignment="center",fgcolor=Blitbuffer.COLOR_BLACK}),
            Ui.textbox(author,content_w,author_height,Tokens.tf("card.author"),
                {alignment="center",fgcolor=Blitbuffer.COLOR_BLACK}),
            Ui.textbox(download_active and "下载中" or (status~="" and status or reading_badge),
                content_w,status_height,Tokens.tf("card.status"),
                {alignment="center",fgcolor=Blitbuffer.COLOR_BLACK}),
        }
        return tappable(width,height,fixed_frame(width,height,{
            bordersize=UiScale.line("thin"),radius=UiScale.radius(5,4,9),
            padding=inset,background=Blitbuffer.COLOR_WHITE,color=Blitbuffer.COLOR_GRAY,
        },body),function(anchor,ges) if callback then callback(book,anchor,ges) end end,
            hold_callback and function(anchor) hold_callback(book,anchor) end or nil)
    end

    local title_h = math.max(UiScale.dp(29, 25, 40), math.min(UiScale.dp(39, 32, 47), math.floor(height * .155)))
    local status_h = status ~= "" and UiScale.dp(18, 15, 25) or 0
    local download_h = download_active and UiScale.dp(4, 3, 6) or 0
    local vgap = UiScale.dp(2, 2, 4)
    local extra_h = status_h + download_h
    local extra_gaps = (status_h > 0 and 1 or 0) + (download_h > 0 and 1 or 0)
    local cover_h = math.max(UiScale.dp(78, 64, 108), height - title_h - extra_h - vgap * (1 + extra_gaps))
    local cover_w = math.max(UiScale.dp(54, 46, 78), math.min(math.floor(inner_w * .995), math.floor(cover_h * .715)))
    -- 用户要求去掉所有封面的百分比角标：占位封面也不用再为角标留空。
    local badge_reserve = downloaded
        and (UiScale.dp(18, 16, 25) + UiScale.dp(2, 1, 4) * 2) or 0
    local cover = image_widget(book.home_cover_path or book.cover_path, cover_w, cover_h, .06)
        or placeholder(cover_w, cover_h, book.title, book.author, badge_reserve)

    local cover_layer = OverlapGroup:new{dimen = Geom:new{w = cover_w, h = cover_h}, allow_mirroring = false}
    cover_layer[#cover_layer + 1] = cover
    if downloaded then
        local badge = UiScale.dp(20, 17, 27)
        local inset = UiScale.dp(2, 1, 4)
        cover_layer[#cover_layer + 1] = OffsetContainer:new{
            x_off = inset, y_off = inset,
            outlined_badge_text("✓", badge, badge, Tokens.tf("badge.glyph")),
        }
    end
    -- 阅读进度百分比角标已按用户要求移除（进度仍在正文/详情里显示）。

    local body = VerticalGroup:new{align = "center", cover_layer, VerticalSpan:new{width = vgap}}
    body[#body + 1] = TextBoxWidget:new{
        text = tostring(book.title or "未命名"),
        face = Tokens.tf("card.title_action"), bold = true, width = inner_w, height = title_h,
        height_adjust = false, height_overflow_show_ellipsis = true, alignment = "center",
    }
    if download_h > 0 then
        body[#body + 1] = VerticalSpan:new{width = vgap}
        body[#body + 1] = CenterContainer:new{
            dimen = Geom:new{w = inner_w, h = download_h},
            progress_bar(math.max(UiScale.dp(44, 38, 68), math.floor(cover_w * .86)), download_h, download_progress),
        }
    elseif status_h > 0 then
        body[#body + 1] = TextBoxWidget:new{
            text = status, face = Tokens.tf("card.badge"), bold = true, width = inner_w, height = status_h,
            height_adjust = false, height_overflow_show_ellipsis = true, alignment = "center", fgcolor = Blitbuffer.COLOR_BLACK,
        }
    end
    return tappable(width, height, CenterContainer:new{dimen = Geom:new{w = width, h = height}, body},
        function(anchor,ges) if callback then callback(book, anchor, ges) end end,
        hold_callback and function(anchor) hold_callback(book, anchor) end or nil)
end

local function home_action_icon(icon, width, height, enabled)
    local size = math.min(width, height, UiScale.dp(25, 22, 34))
    return Ui.icon(icon, width, height, size, {
        icon_key = icon,
        face = UiScale.iconFace("cfont", 20, 27, 17),
        fgcolor = enabled and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_GRAY,
    })
end

local function action_button(entry, width, height)
    local enabled = entry.enabled ~= false
    local icon_h = math.max(UiScale.dp(24, 21, 33), math.floor(height * .42))
    local gap_h = UiScale.dp(2, 1, 4)
    local label_h = math.max(UiScale.dp(17, 15, 23), math.floor(height * .27))
    local body = VerticalGroup:new{
        align = "center",
        home_action_icon(tostring(entry.icon_key or entry.icon or "•"), width, icon_h, enabled),
        VerticalSpan:new{width = gap_h},
        CenterContainer:new{
            dimen = Geom:new{w = width, h = label_h},
            TextWidget:new{
                text = tostring(entry.label or ""),
                face = Tokens.tf("action.label"),
                bold = true,
                fgcolor = enabled and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_GRAY,
            },
        },
    }
    local child = OverlapGroup:new{dimen = Geom:new{w = width, h = height}, allow_mirroring = false}
    child[#child + 1] = CenterContainer:new{dimen = Geom:new{w = width, h = height}, body}
    if entry.badge and tostring(entry.badge) ~= "" then
        local badge_w = math.max(UiScale.dp(22, 18, 32), math.min(UiScale.dp(42, 34, 56), UiScale.dp(12, 10, 18) + U.utf8_len(tostring(entry.badge)) * UiScale.dp(8, 6, 10)))
        local badge_h = math.max(UiScale.dp(18, 15, 24), math.floor(height * .24))
        child[#child + 1] = OffsetContainer:new{
            x_off = math.max(0, width - badge_w - UiScale.dp(4, 3, 7)), y_off = UiScale.dp(2, 1, 4),
            fixed_frame(badge_w, badge_h, {
                bordersize = UiScale.line("thin"),
                radius = UiScale.radius(4, 3, 7),
                padding = UiScale.dp(1, 1, 3),
                background = Blitbuffer.COLOR_WHITE,
            }, TextWidget:new{text = tostring(entry.badge), face = Tokens.tf("badge.mini"), bold = true}),
        }
    end
    local cb = entry.callback
    local wrapped = cb and function(anchor, ges)
        if Autotest.enabled() then
            Autotest.log("action_tap " .. tostring(entry.label)
                .. " anchor.x=" .. tostring(anchor and anchor.x or "?"))
        end
        cb(anchor, ges)
    end or nil
    return tappable(width, height, child, enabled and wrapped or nil, enabled and entry.hold_callback or nil)
end

local function action_bar(actions, width, height)
    actions = actions or {}
    if #actions == 0 then return fixed_frame(width, height, {background = Blitbuffer.COLOR_WHITE}) end
    local gap = UiScale.dp(2, 2, 5)
    local item_w = math.floor((width - gap * (#actions - 1)) / #actions)
    local row = HorizontalGroup:new{align = "center"}
    for index, entry in ipairs(actions) do
        row[#row + 1] = action_button(entry, item_w, height)
        if index < #actions then row[#row + 1] = HorizontalSpan:new{width = gap} end
    end
    local layered = OverlapGroup:new{dimen = Geom:new{w = width, h = height}, allow_mirroring = false}
    -- 0.6.291：按钮排原来没有自己的底，透出整页浅灰，五个按钮连成一条灰带。
    -- 补一层纸白底，只有图标/文字按启用状态取色（不启用时为灰）。
    layered[#layered + 1] = fixed_frame(width, height, {
        bordersize = 0, background = Blitbuffer.COLOR_WHITE,
    })
    layered[#layered + 1] = row
    layered[#layered + 1] = OffsetContainer:new{
        x_off = 0, y_off = math.max(0, height - UiScale.line("thin")),
        LineWidget:new{background = Blitbuffer.COLOR_GRAY, dimen = Geom:new{w = width, h = UiScale.line("thin")}},
    }
    return layered
end

local function category_tabs(tabs, width, height, on_more)
    tabs = tabs or {}
    if #tabs == 0 then return fixed_frame(width, height, {background = Blitbuffer.COLOR_WHITE}) end
    local gap = UiScale.dp(3, 2, 6)
    local more_w = on_more and math.max(UiScale.dp(34, 30, 50), math.floor(width * .055)) or 0
    local tabs_w = math.max(1, width - (more_w > 0 and more_w + gap or 0))
    local item_w = math.floor((tabs_w - gap * (#tabs - 1)) / #tabs)
    local visual_x = UiScale.dp(2, 2, 4)
    local visual_y = UiScale.dp(3, 2, 5)
    local row = HorizontalGroup:new{align = "center"}
    for index, tab in ipairs(tabs) do
        local label = tostring(tab.title or "")
        if tonumber(tab.count) then label = label .. " " .. tostring(tab.count) end
        local visual_w = math.max(1, item_w - visual_x * 2)
        local visual_h = math.max(1, height - visual_y * 2)
        local visual = fixed_frame(visual_w, visual_h, {
            bordersize = 0,
            padding = UiScale.dp(1, 1, 2),
            radius = UiScale.radius(7, 5, 11),
            background = tab.selected and Blitbuffer.COLOR_LIGHT_GRAY or Blitbuffer.COLOR_WHITE,
        }, Ui.textbox(label, math.max(1, visual_w - UiScale.dp(8, 6, 12)), visual_h,
            Tokens.tf("tab.label"), {
                bold = tab.selected == true, alignment = "center", halign = "center",
                fgcolor = Blitbuffer.COLOR_BLACK,
            }))
        local item = OverlapGroup:new{dimen = Geom:new{w = item_w, h = height}, allow_mirroring = false}
        item[#item + 1] = OffsetContainer:new{x_off = visual_x, y_off = visual_y, visual}
        -- Keep the full tab hit target even though the selected visual is a
        -- compact pill. This avoids shrinking touch targets on smaller Kindles.
        row[#row + 1] = tappable(item_w, height, item, tab.on_tap)
        if index < #tabs then row[#row + 1] = HorizontalSpan:new{width = gap} end
    end
    if on_more then
        row[#row + 1] = HorizontalSpan:new{width = gap}
        row[#row + 1] = tappable(more_w, height,
            Ui.icon("grid", more_w, height, UiScale.dp(20, 17, 27), {
                face = UiScale.iconFace("cfont", 15, 21, 12),
            }), on_more)
    end
    return row
end

local function empty_section(width, height, text, callback)
    -- 0.6.200：书架为空时给一个带图标/标题/下一步的空态；空间不够则退回单行文案。
    local ok_empty, Empty = guard(require, "xread.miui.empty_state")
    if ok_empty and Empty and height and height >= UiScale.dp(180, 160, 240) then
        local widget = Empty.build("shelf", { width = width, height = height })
        return tappable(width, height, widget, callback)
    end
    return tappable(width, height, fixed_frame(width, height, {
        bordersize = 0,
        padding = UiScale.dp(7, 6, 12),
        background = Blitbuffer.COLOR_WHITE,
    }, Ui.textbox(tostring(text or "暂时没有内容"), math.max(1, width - 32),
        math.max(1, height - UiScale.dp(14, 12, 24)), Tokens.tf("grid.empty_title"), {
            bold = true, alignment = "center", halign = "center", fgcolor = Blitbuffer.COLOR_BLACK,
        })), callback)
end

return {
    OffsetContainer = OffsetContainer,
    RoundedImageContainer = RoundedImageContainer,
    guard = guard,
    intro_of = intro_of,
    background = background,
    tappable = tappable,
    text_button = text_button,
    image_widget = image_widget,
    placeholder = placeholder,
    solid_bar = solid_bar,
    progress_bar = progress_bar,
    section_header = section_header,
    notice_strip = notice_strip,
    home_card_outer_inset = home_card_outer_inset,
    hero_card = hero_card,
    hero_card_classic = hero_card_classic,
    welcome_card = welcome_card,
    shelf_folder_card = shelf_folder_card,
    outlined_badge_text = outlined_badge_text,
    shelf_cover_target_size = shelf_cover_target_size,
    shelf_book_card = shelf_book_card,
    home_action_icon = home_action_icon,
    action_button = action_button,
    action_bar = action_bar,
    category_tabs = category_tabs,
    empty_section = empty_section,
}
