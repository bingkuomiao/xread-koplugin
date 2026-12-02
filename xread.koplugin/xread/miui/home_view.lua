local Autotest = require("xread.autotest")
local Blitbuffer = require("ffi/blitbuffer")
local _ = require("gettext")
local T = require("ffi/util").template
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local GestureBridge = require("xread.miui.gesture_bridge")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local ImageWidget = require("ui/widget/imagewidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local LineWidget = require("ui/widget/linewidget")
local OverlapGroup = require("ui/widget/overlapgroup")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local logger = require("logger")
local U = require("xread.miui.util")
local ShelfProgress = require("xread.miui.shelf_progress")
local Config = require("xread.miui.config")
local UiScale = require("xread.miui.ui_scale")
local Ui = require("xread.miui.ui_components")
local HeaderLayout = require("xread.miui.home_header_layout")
local Memory = require("xread.miui.memory")
local Prims = require("xread.miui.ui_primitives")
local Repaint = require("xread.miui.repaint")

local Screen = Device.screen
local live_widget
local home_generation = 0

local function face(name, nominal, maximum, minimum)
    return UiScale.face(name, nominal, maximum, minimum)
end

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
    return tappable(width, height, fixed_frame(width, height, {
        bordersize = options.borderless and 0 or UiScale.line("thin"),
        padding = UiScale.dp(3, 2, 6),
        background = Blitbuffer.COLOR_WHITE,
    }, TextWidget:new{
        text = tostring(text or ""),
        face = face(options.font or "smallinfofont", options.size or 12, options.maximum or 16),
        bold = options.bold ~= false,
        fgcolor = options.fgcolor or Blitbuffer.COLOR_BLACK,
    }), callback)
end

local function image_widget(path, width, height, ink_boost)
    if not path or path == "" then return nil end
    local image
    local ok = pcall(function()
        image = ImageWidget:new{
            file = path,
            width = width,
            height = height,
            -- Stretch into the cover box. Book covers are already close to the
            -- target ratio, and this avoids the visible inner blank frame that
            -- scale-to-fit produced on Kindle.
            scale_factor = nil,
            -- Always use MuPDF scaling for covers. Legacy scaling is faster on
            -- a few old devices but visibly softer at small e-ink sizes.
            use_legacy_image_scaling = false,
            -- 低内存设备不进全局 ImageCache：缓存里每张封面都是一份常驻
            -- Blitbuffer，首页+书架+翻过的页会一直堆着；交给 widget 自己
            -- 持有，widget 树 free() 时立刻回收。
            file_do_cache = Memory.cover_do_cache(),
        }
        image:getSize()
    end)
    if ok and image then
        return RoundedImageContainer:new{
            width = width,
            height = height,
            radius = UiScale.radius(7, 5, 13),
            ink_boost = tonumber(ink_boost) or .08,
            image,
        }
    end
    if image and image.free then pcall(image.free, image) end
    return nil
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
    body[#body + 1] = TextBoxWidget:new{
        text = U.utf8_truncate(title, 24, "…"),
        face = face("cfont", 10.8, 15.5), bold = true,
        width = math.max(1, content_w - UiScale.dp(4, 3, 7)), height = title_h,
        height_adjust = false, height_overflow_show_ellipsis = true, alignment = "center",
    }
    if author ~= "" then
        body[#body + 1] = TextBoxWidget:new{
            text = U.utf8_truncate(author, 18, "…"),
            face = face("smallinfofont", 7.8, 10.8),
            width = math.max(1, content_w - UiScale.dp(4, 3, 7)), height = author_h,
            height_adjust = false, height_overflow_show_ellipsis = true, alignment = "center",
            fgcolor = Blitbuffer.COLOR_BLACK,
        }
    end
    return fixed_frame(width, height, {
        bordersize = UiScale.line("thin"),
        radius = UiScale.radius(6, 4, 12),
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
        text=label, face=face("smallinfofont",11.2,15.2), bold=true,
    }}
    local n = tonumber(count)
    if n and n > 0 then
        left_inner[#left_inner + 1] = HorizontalSpan:new{width = UiScale.dp(7, 5, 10)}
        left_inner[#left_inner + 1] = TextWidget:new{
            text = T(_("共 %1 本"), tostring(math.floor(n))),
            face = face("cfont", 9.8, 13, 8.2), fgcolor = INK.muted,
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
                Ui.text(tostring(filter_label or "筛选"),right_w,height,face("smallinfofont",10.5,14.5),{bold=true})), on_more)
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
            face = face("smallinfofont", 10.5, 15),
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
    local title_face = face("cfont", mini and 13.0 or (compact and 13.8 or 14.6),
        mini and 17.4 or (compact and 18.6 or 19.6), mini and 11.2 or 12.2)
    local title_line_h = UiScale.dp(22, 19, 30)
    if title_face and title_face.ftsize and type(title_face.ftsize.getHeightAndAscender) == "function" then
        local ok, fh = pcall(title_face.ftsize.getHeightAndAscender, title_face.ftsize)
        if ok and tonumber(fh) and tonumber(fh) > 0 then title_line_h = math.floor(tonumber(fh) + .5) end
    end
    local title_h = math.max(UiScale.dp(38, 34, 52), title_line_h * 2 + UiScale.dp(2, 1, 3))
    -- 卡片底部：进度条上方恢复一行「阅读进度 N%」（用户要求；图3）。
    -- 这行占用的是简介与进度条之间的空档，不动 body_h / 封面尺寸。
    local bar_track_h = math.max(UiScale.line("thick"), UiScale.dp(3, 2, 5))
    local bar_slot_h = math.max(bar_track_h, UiScale.dp(9, 8, 12))
    local bar_h = bar_slot_h + section_gap
    local progress_label_face = face("smallinfofont", 9.8, 13.0, 8.2)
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
        local ok, year = pcall(os.date, "%Y", published_number)
        published_date = ok and tostring(year or "") or ""
    elseif published_date ~= "" then
        published_date = U.utf8_truncate(published_date, 16, "…")
    end
    local format = U.trim(tostring(book.format or "")):upper()
    local edition = U.trim(tostring(book.edition_text or ""))
    local recent_line = U.trim(tostring(book.last_read_text or ""))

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
    local intro_text = U.intro_text(book.description or book.intro or book.summary or "")
    if intro_text == "" then intro_text = "暂无简介" end
    local meta_line = U.trim(tostring(book.meta_line or ""))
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
    local function info_line(text, y, bold, size)
        if text == "" then return end
        info[#info + 1] = OffsetContainer:new{x_off = 0, y_off = y, TextBoxWidget:new{
            text = text,
            face = face("smallinfofont", size or (mini and 9.2 or 9.8), mini and 12.2 or 13.0, mini and 7.6 or 8.0),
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
        local eyebrow_face = face("smallinfofont", mini and 8.4 or 8.8, mini and 11.4 or 12.0, mini and 7.0 or 7.2)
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
    pcall(function()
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
            radius = UiScale.radius(9, 6, 15),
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
        local ok, year = pcall(os.date, '%Y', timestamp)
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
    local description = U.intro_text(book.description or book.intro or book.summary)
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
        face=face('cfont',17,22),bold=true,width=title_w,height=title_h,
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
            text=value,face=face('smallinfofont',10.5,15),bold=i==2,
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
                Ui.textbox(labels[i],w,label_h,face('smallinfofont',8.1,10.9,6.8),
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
        put(stats_x+icon_w,y,Ui.text(title,source_w,header_h,face('smallinfofont',9.6,13),
            {bold=true,halign='left'}))
        local right_x=stats_x+icon_w+source_w
        put(right_x,y,Ui.text(time_label(stats),math.max(1,stats_x+stats_w-right_x),header_h,
            face('smallinfofont',9.6,13),{bold=true,halign='right'}))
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
            text=description,face=face('smallinfofont',10.6,14.6),width=text_w,height=intro_h,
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
            radius = UiScale.radius(9, 6, 15),
            background = Blitbuffer.COLOR_WHITE,
        }, VerticalGroup:new{
            align = "center",
            TextWidget:new{text = "开始阅读", face = UiScale.iconFace("cfont", 18, 24), bold = true},
            VerticalSpan:new{width = UiScale.dp(7, 5, 10)},
            TextWidget:new{
                text = "从书架选择一本内容",
                face = face("smallinfofont", 11, 14),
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
            text = tostring(folder.title or "文件夹"), face = face("cfont", 11.8, 16.5), bold = true,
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
            Ui.textbox(book_title,content_w,title_height,face("cfont",11.0,15.5),
                {bold=true,alignment="center",fgcolor=Blitbuffer.COLOR_BLACK}),
            Ui.textbox(author,content_w,author_height,face("smallinfofont",8.7,12.2),
                {alignment="center",fgcolor=Blitbuffer.COLOR_BLACK}),
            Ui.textbox(download_active and "下载中" or (status~="" and status or reading_badge),
                content_w,status_height,face("smallinfofont",8.5,11.8),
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
            outlined_badge_text("✓", badge, badge, face("cfont", 9.4, 13.5)),
        }
    end
    -- 阅读进度百分比角标已按用户要求移除（进度仍在正文/详情里显示）。

    local body = VerticalGroup:new{align = "center", cover_layer, VerticalSpan:new{width = vgap}}
    body[#body + 1] = TextBoxWidget:new{
        text = tostring(book.title or "未命名"),
        face = face("cfont", 11.5, 16), bold = true, width = inner_w, height = title_h,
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
            text = status, face = face("smallinfofont", 8.5, 12), bold = true, width = inner_w, height = status_h,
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
                face = face("smallinfofont", 9.5, 13),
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
            }, TextWidget:new{text = tostring(entry.badge), face = face("smallinfofont", 9, 11), bold = true}),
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
            face("smallinfofont", 10.8, 15), {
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
    return tappable(width, height, fixed_frame(width, height, {
        bordersize = 0,
        padding = UiScale.dp(7, 6, 12),
        background = Blitbuffer.COLOR_WHITE,
    }, Ui.textbox(tostring(text or "暂时没有内容"), math.max(1, width - 32),
        math.max(1, height - UiScale.dp(14, 12, 24)), face("smallinfofont", 11, 15), {
            bold = true, alignment = "center", halign = "center", fgcolor = Blitbuffer.COLOR_BLACK,
        })), callback)
end

local HomeWidget = InputContainer:extend{
    name = "miuread_home",
    covers_fullscreen = true,
    stop_events_propagation = true,
    opts = nil,
    dimen = nil,
    header_dimen = nil,
    content_dimen = nil,
    section_dimen = nil,
    _miu_closed = false,
    _quick_panel_pending = false,
}


function HomeWidget:_notify_resume_interaction(kind)
    local callback=self._miu_resume_interaction_callback
    if not callback then return end
    local now=U.now()
    if now-(tonumber(self._miu_last_interaction_at) or 0)<.06 then return end
    self._miu_last_interaction_at=now
    local first=self._miu_resume_waiting_interaction==true
    self._miu_resume_waiting_interaction=false
    pcall(callback,first,tostring(kind or "input"))
end

function HomeWidget:handleEvent(event)
    -- ReaderUI may keep the already-built home underneath the document during
    -- page transitions. A parked home must be completely inert so its gesture
    -- ranges and child TapBoxes can never compete with the reader.
    if self._miu_input_suspended==true then return true end
    if event and event.handler=="onGesture" then
        self:_notify_resume_interaction("gesture")
        local ges=event.args and event.args[1]
        local direction=ges and ges.direction
        local gesture=ges and ges.ges
        local pos=ges and (ges.start_pos or ges.pos)
        local shelf_owned=(direction=="west" or direction=="east") and pos and self.section_dimen
            and pos.x>=self.section_dimen.x and pos.x<=self.section_dimen.x+self.section_dimen.w
            and pos.y>=self.section_dimen.y and pos.y<=self.section_dimen.y+self.section_dimen.h
        local top_owned=direction=="south" and pos and self.top_swipe_dimen
            and pos.x>=self.top_swipe_dimen.x and pos.x<=self.top_swipe_dimen.x+self.top_swipe_dimen.w
            and pos.y>=self.top_swipe_dimen.y and pos.y<=self.top_swipe_dimen.y+self.top_swipe_dimen.h
        if top_owned and (gesture == "swipe" or gesture == "pan_release")
            and self:_open_quick_panel_from_gesture(ges) then
            return true
        end
        local pointer_action=gesture=="tap" or gesture=="hold" or gesture=="hold_release"
            or gesture=="double_tap" or gesture=="two_finger_tap"

        -- Visible MiuRead controls get pointer input first. If no child consumes
        -- the pointer gesture, hand it to KOReader's configured Gesture Manager
        -- before this fullscreen page stops propagation.
        if pointer_action then
            if self:propagateEvent(event) then return true end
            if GestureBridge.dispatch(ges) then return true end
            return true
        end

        -- Configured edge/corner gestures take priority over the shelf's broad
        -- horizontal swipe area. This keeps left/right edge actions available
        -- without letting ordinary shelf swipes leak through to KOReader.
        if GestureBridge.dispatchEdge and GestureBridge.dispatchEdge(ges) then return true end
        if not shelf_owned and GestureBridge.dispatch(ges) then return true end
    end
    return InputContainer.handleEvent(self,event)
end

function HomeWidget:_add(children, x, y, widget)
    children[#children + 1] = OffsetContainer:new{x_off = x, y_off = y, widget}
end

function HomeWidget:_metrics()
    local scale = UiScale.metrics()
    local sw, sh = scale.sw, scale.sh
    local portrait = scale.portrait
    local margin = math.max(UiScale.dp(7, 7, 15), math.min(UiScale.dp(12, 9, 18), math.floor(scale.short * .016)))
    local items=self.opts and self.opts.header_items
    local all_hidden=type(items)=="table"
    if all_hidden then
        for _,key in ipairs({"title","account","wifi","bluetooth","sync","battery","tools"}) do
            if items[key]~=false and (key~="bluetooth" or self.opts.bluetooth_visible==true) then
                all_hidden=false
                break
            end
        end
    end
    local header_hidden = self.opts and (self.opts.header_visible == false or all_hidden)
    local header_h = portrait
        and math.max(UiScale.dp(42, 42, 58), math.min(UiScale.dp(56, 48, 64), math.floor(sh * .052)))
        or math.max(UiScale.dp(38, 38, 52), math.min(UiScale.dp(48, 42, 56), math.floor(sh * .068)))
    local gap = math.max(UiScale.dp(4, 4, 8), math.min(UiScale.dp(7, 5, 10), math.floor(sh * .006)))
    local line = header_hidden and 0 or UiScale.line("thin")
    local body_y = header_hidden and margin or (margin + header_h + line + gap)
    if header_hidden then header_h = 0; gap = 0 end
    return {
        sw = sw,
        sh = sh,
        portrait = portrait,
        margin = margin,
        gap = gap,
        line = line,
        content_w = sw - margin * 2,
        header_h = header_h,
        body_y = body_y,
        body_h = sh - body_y - margin,
    }
end

function HomeWidget:_register_top_swipe(m)
    if not Device:isTouchDevice() then self.ges_events={}; return end
    -- Own only the true status/header strip. The previous 18–26% zone
    -- overlapped the recent-reading card and competed with KOReader gestures,
    -- which made a pull-down feel delayed on Kindle.
    local top_h
    if m.header_h==0 then
        -- Hidden header still keeps an edge swipe escape hatch, but it must
        -- not claim a large part of the bookshelf now moved toward the top.
        top_h=math.min(math.floor(m.sh*.055),UiScale.dp(46,38,62))
    else
        top_h = math.max(m.header_h + m.margin + m.gap, math.floor(m.sh * .10))
        top_h = math.min(math.floor(m.sh * .14), math.max(top_h, UiScale.dp(82, 72, 118)))
    end
    self.top_swipe_dimen = Geom:new{x = 0, y = 0, w = m.sw, h = math.min(m.sh, top_h)}
    self.ges_events={
        HomeQuickPanelSwipe={GestureRange:new{
            ges="swipe",
            range=function() return self.top_swipe_dimen end,
        }},
        HomeQuickPanelPanRelease={GestureRange:new{
            ges="pan_release",
            range=function() return self.top_swipe_dimen end,
        }},
        HomeShelfSwipe={GestureRange:new{
            ges="swipe",
            range=function() return self.section_dimen or self.content_dimen end,
        }},
    }
end

function HomeWidget:_open_quick_panel_from_gesture(ges)
    local direction = ges and ges.direction
    local start = ges and (ges.start_pos or ges.pos)
    local in_top = start and self.top_swipe_dimen
        and start.x >= self.top_swipe_dimen.x and start.x <= self.top_swipe_dimen.x + self.top_swipe_dimen.w
        and start.y >= self.top_swipe_dimen.y and start.y <= self.top_swipe_dimen.y + self.top_swipe_dimen.h
    if direction == "south" and in_top and self.opts and self.opts.on_quick_panel then
        if self._quick_panel_pending then return true end
        self._quick_panel_pending=true
        -- Finish the gesture dispatch before building the panel. This avoids
        -- competing with the underlying Gesture Manager in the same event.
        UIManager:nextTick(function()
            if self._miu_closed then return end
            self._quick_panel_pending=false
            if self.opts and self.opts.on_quick_panel then self.opts.on_quick_panel() end
        end)
        return true
    end
    return false
end
function HomeWidget:onHomeQuickPanelSwipe(_, ges)
    return self:_open_quick_panel_from_gesture(ges)
end
function HomeWidget:onHomeQuickPanelPanRelease(_, ges)
    return self:_open_quick_panel_from_gesture(ges)
end

function HomeWidget:onHomeShelfSwipe(_,ges)
    if not (ges and self.opts and self.opts.on_shelf_page) then return false end
    if ges.direction=="west" then self.opts.on_shelf_page(1); return true end
    if ges.direction=="east" then self.opts.on_shelf_page(-1); return true end
    return false
end

function HomeWidget:_build_header(children, m)
    self._header_text_refs={}
    self._header_field_dimens={}
    if m.header_h==0 then return end
    local edge_pad=math.max(UiScale.dp(7,6,12),math.floor(m.content_w*.010))
    local header_x=m.margin+edge_pad
    local header_w=math.max(1,m.content_w-edge_pad*2)
    local fields=type(self.opts.header_items)=="table" and self.opts.header_items or {}
    local function enabled(key) return fields[key]~=false end
    local icon_size=UiScale.dp(20,18,28)
    local min_hit=math.max(UiScale.dp(38,32,48),icon_size+UiScale.dp(12,8,18))
    local inside=UiScale.dp(3,2,5)
    local items={}
    local function add(key,w,make,callback,priority)
        if enabled(key) and (key~="bluetooth" or self.opts.bluetooth_visible==true) then
            items[#items+1]={key=key,width=math.max(min_hit,math.floor(w)),make=make,callback=callback,priority=priority or 0}
        end
    end
    local title_face=face("cfont",16.8,21)
    local label_face=face("smallinfofont",10.8,14.8)
    local function measured(str,font,bold)
        local text=TextWidget:new{text=tostring(str or ""),face=font,bold=bold==true}
        local size=text:getSize()
        local w=math.ceil(size.w or min_hit)
        if text.free then pcall(text.free,text) end
        return math.max(1,w)
    end
    local account=tostring(self.opts.account_name or "")
    if account=="" then account="未登录" end
    local battery=tostring(self.opts.battery_text or "--%")
    local sync=tostring(self.opts.sync_text or "已连接")
    local account_width=math.min(math.floor(header_w*.22),measured(account,label_face,true)+inside*2)
    local battery_width=math.max(min_hit,icon_size+UiScale.dp(3,2,5)+measured("100%",label_face,true)+inside*2)
    local sync_width=math.min(math.floor(header_w*.19),icon_size+UiScale.dp(3,2,5)+measured(sync,label_face,true)+inside*2)
    local time_string=tostring(self.opts.time_text or "--:--")
    local time_cell
    add("title",measured(self.opts.title or "觅阅",title_face,true)+inside*2,function(w)
        return Ui.text(self.opts.title or "觅阅",w,m.header_h,title_face,{bold=true})
    end,self.opts.on_header_title,0)
    local account_cell
    add("account",account_width,function(w)
        account_cell=Ui.textbox(account,w,m.header_h,label_face,{bold=true,alignment="center",halign="center"})
        return account_cell
    end,self.opts.on_account,4)
    add("wifi",min_hit,function(w)
        return Ui.icon(self.opts.wifi_icon or "wifi",w,m.header_h,icon_size,{icon_key=self.opts.wifi_icon or "wifi"})
    end,self.opts.on_wifi or self.opts.on_quick_panel,0)
    add("bluetooth",min_hit,function(w)
        return Ui.icon("bluetooth",w,m.header_h,icon_size,{icon_key="bluetooth"})
    end,self.opts.on_bluetooth or self.opts.on_quick_panel,5)
    local sync_cell
    add("sync",sync_width,function(w)
        local icon_w=icon_size+UiScale.dp(3,2,5)
        sync_cell=Ui.textbox(sync,math.max(1,w-icon_w),m.header_h,label_face,{bold=true,alignment="center"})
        return HorizontalGroup:new{align="center",Ui.icon("sync",icon_size,m.header_h,icon_size),sync_cell}
    end,self.opts.on_sync or self.opts.on_quick_panel,3)
    local battery_cell
    add("battery",battery_width,function(w)
        local icon_w=icon_size+UiScale.dp(3,2,5)
        battery_cell=Ui.textbox(battery,math.max(1,w-icon_w),m.header_h,label_face,{bold=true,alignment="center"})
        return HorizontalGroup:new{align="center",Ui.icon("battery",icon_size,m.header_h,icon_size),battery_cell}
    end,self.opts.on_battery,2)
    add("time",measured(time_string,label_face,true)+inside*2,function(w)
        time_cell=Ui.textbox(time_string,w,m.header_h,label_face,{bold=true,alignment="center",halign="center"})
        return time_cell
    end,nil,1)
    add("tools",min_hit,function(w)
        -- 「更多」用三横杠（menu）图标，与正文工具栏保持一致
        return Ui.icon("menu",w,m.header_h,icon_size,{icon_key="menu"})
    end,function()
        if self.opts and self.opts.on_menu then self.opts.on_menu()
        elseif self.opts and self.opts.on_quick_panel then self.opts.on_quick_panel() end
    end,0)
    local arranged=HeaderLayout.arrange(header_w,items,UiScale.dp(8,6,14))
    self._header_layout=arranged
    local header=HorizontalGroup:new{align="center"}
    local cursor=0
    for _,item in ipairs(arranged) do
        local space=item.x-cursor
        if space>0 then header[#header+1]=HorizontalSpan:new{width=space} end
        local visual=item.make(item.width)
        local target=CenterContainer:new{dimen=Geom:new{w=item.width,h=m.header_h},visual}
        header[#header+1]=tappable(item.width,m.header_h,target,item.callback)
        self._header_field_dimens[item.key]=Geom:new{x=header_x+item.x,y=m.margin,w=item.width,h=m.header_h}
        cursor=item.x+item.width
    end
    self._header_text_refs={
        account=account_cell and account_cell[1] or nil,
        sync=sync_cell and sync_cell[1] or nil,
        battery=battery_cell and battery_cell[1] or nil,
        time=time_cell and time_cell[1] or nil,
    }
    self:_add(children,header_x,m.margin,header)
    self:_add(children,m.margin,m.margin+m.header_h,LineWidget:new{
        background=Blitbuffer.COLOR_GRAY,dimen=Geom:new{w=m.content_w,h=m.line or UiScale.line("thin")},
    })
end

function HomeWidget:_grid_geometry(m, width, available_h, count, force_rows)
    local columns = 4
    -- 首页封面维持 4×2（用户明确要求不变）；末页留空格，不放大剩余封面。
    local rows = force_rows or 2
    rows = math.max(1, math.min(rows, 2))
    local col_gap = math.max(UiScale.dp(2, 2, 4), math.floor(m.gap * .55))
    local row_gap = math.max(UiScale.dp(3, 2, 5), math.floor(m.gap * .65))
    if rows == 2 and math.floor((available_h - row_gap) / 2) < UiScale.dp(118, 96, 170) then rows = 1 end
    local card_w = math.max(1, math.floor((width - col_gap * (columns - 1)) / columns))
    local raw_card_h = math.max(1, math.floor((available_h - row_gap * (rows - 1)) / rows))
    local preferred_card_h = math.max(UiScale.dp(160, 132, 228), math.floor(card_w * 1.80))
    local card_h = math.min(raw_card_h, preferred_card_h)
    return columns, rows, col_gap, row_gap, card_w, card_h
end

local function shelf_book_key(book)
    if type(book) ~= "table" then return "" end
    local id = tostring(book.bookId or book.book_id or "")
    if id ~= "" then return id end
    local file = tostring(book.file or "")
    if file ~= "" then return "file:" .. file end
    return ""
end

function HomeWidget:_render_grid(children, m, x, y, width, height, books, on_open, on_hold, force_rows)
    if #books == 0 then return 0 end
    local columns, rows, col_gap, row_gap, card_w, card_h = self:_grid_geometry(m, width, height, #books, force_rows)
    if Autotest.enabled() then
        Autotest.logf("home_shelf_geom rows=%d cols=%d card=%dx%d progress_badge=off",
            rows, columns, card_w, card_h)
        Autotest.flush()
    end
    local capacity = columns * rows
    local slot = 0
    for _,book in ipairs(books) do
        local folder=book and (book.local_folder==true or book.kind=="folder")
        if slot>=capacity then break end
        local row = math.floor(slot / columns)
        local col = slot % columns
        local item_w = card_w
        local item_x = x + col * (card_w + col_gap)
        local item_y = y + row * (card_h + row_gap)
        self:_add(children,item_x,item_y,shelf_book_card(book, item_w, card_h, on_open, on_hold,self.opts.show_shelf_covers~=false))
        if self._building_shelf_slots and not folder then
            local key=shelf_book_key(book)
            if key~="" then
                self._building_shelf_slots[key]={
                    parent=children,index=#children,x=item_x,y=item_y,w=item_w,h=card_h,book=book,
                }
            end
        end
        slot = slot + 1
    end
    return rows * card_h + math.max(0, rows - 1) * row_gap
end

local function page_footer(width, height, page, pages, on_page)
    page = math.max(1, tonumber(page) or 1)
    pages = math.max(1, tonumber(pages) or 1)
    local arrow_w = math.max(UiScale.dp(54, 48, 88), math.floor(width * .18))
    local middle_w = math.max(1, width - arrow_w * 2)
    local row = HorizontalGroup:new{align = "center"}
    table.insert(row, text_button("‹", arrow_w, height, page > 1 and function() on_page(-1) end or nil, {
        borderless = true, font = "cfont", size = 17, maximum = 21,
        fgcolor = page > 1 and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_GRAY,
    }))
    -- 页码统计不准，去掉中间页码，只保留翻页箭头（占位保持箭头在两端）
    table.insert(row, CenterContainer:new{dimen = Geom:new{w = middle_w, h = height}, TextWidget:new{
        text = "",
        face = face("smallinfofont", 9, 12),
        bold = true,
        fgcolor = Blitbuffer.COLOR_BLACK,
    }})
    table.insert(row, text_button("›", arrow_w, height, page < pages and function() on_page(1) end or nil, {
        borderless = true, font = "cfont", size = 17, maximum = 21,
        fgcolor = page < pages and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_GRAY,
    }))
    return row
end

local function dashboard_clock_card(width, height, time_text, date_text)
    local pad = UiScale.dp(8, 7, 13)
    local inner_w = math.max(1, width - pad * 2)
    local inner_h = math.max(1, height - pad * 2)
    local time_h = math.max(UiScale.dp(42, 36, 58), math.floor(inner_h * .62))
    local date_h = math.max(1, inner_h - time_h)
    local time_box = Ui.textbox(tostring(time_text or "--:--"), inner_w, time_h,
        face("cfont", 25, 34, 21), {
            bold = true, alignment = "center", halign = "center", fgcolor = Blitbuffer.COLOR_BLACK,
        })
    local date_box = Ui.textbox(tostring(date_text or ""), inner_w, date_h,
        face("smallinfofont", 10.2, 14), {
            bold = true, alignment = "center", halign = "center", fgcolor = Blitbuffer.COLOR_BLACK,
            height_overflow_show_ellipsis = true,
        })
    local card = fixed_frame(width, height, {
        bordersize = UiScale.line("thin"), radius = UiScale.radius(9, 6, 15),
        padding = pad, background = Blitbuffer.COLOR_WHITE, color = Blitbuffer.COLOR_GRAY,
    }, VerticalGroup:new{align = "center", time_box, date_box})
    return card, {time = time_box[1], date = date_box[1]}
end

local DASH_WEEKDAY = {"一", "二", "三", "四", "五", "六", "日"}

local function dashboard_duration(seconds)
    seconds = math.max(0, math.floor(tonumber(seconds) or 0))
    local hours = math.floor(seconds / 3600)
    local minutes = math.floor((seconds % 3600) / 60)
    if hours > 0 then return tostring(hours) .. "小时" .. tostring(minutes) .. "分" end
    return tostring(minutes) .. "分钟"
end

local function dashboard_short_duration(seconds)
    seconds = math.max(0, math.floor(tonumber(seconds) or 0))
    local hours = math.floor(seconds / 3600)
    local minutes = math.floor((seconds % 3600) / 60)
    if hours > 0 then return tostring(hours) .. "时" .. tostring(minutes) .. "分" end
    return tostring(minutes) .. "分"
end

local function dashboard_week_cells(stats, width, height)
    stats = type(stats) == "table" and stats or {}
    local rows = type(stats.daily) == "table" and stats.daily or {}
    local threshold = math.max(0, tonumber(stats.threshold) or 1)
    local gap = math.max(1, UiScale.dp(2, 1, 3))
    local cell_w = math.max(1, math.floor((width - gap * 6) / 7))
    local label_h = math.max(UiScale.dp(14, 12, 19), math.floor(height * .34))
    local mark_h = math.max(1, height - label_h)
    local mark_size = math.max(UiScale.dp(12, 10, 17), math.min(math.floor(cell_w * .64), math.floor(mark_h * .76)))
    local marks = HorizontalGroup:new{align = "center"}
    local labels = HorizontalGroup:new{align = "center"}
    for index = 1, 7 do
        local row = rows[index] or {}
        local checked = (tonumber(row.seconds) or 0) >= threshold and row.future ~= true
        local mark
        if checked then
            mark = fixed_frame(mark_size, mark_size, {
                bordersize = 0, padding = 0, radius = math.floor(mark_size / 2),
                background = Blitbuffer.COLOR_BLACK, color = Blitbuffer.COLOR_BLACK,
            }, Widget:new{dimen = Geom:new{w = 1, h = 1}})
        else
            mark = fixed_frame(mark_size, mark_size, {
                bordersize = math.max(1, UiScale.line("thick")), padding = 0, radius = math.floor(mark_size / 2),
                background = Blitbuffer.COLOR_WHITE, color = Blitbuffer.COLOR_BLACK,
            }, Widget:new{dimen = Geom:new{w = 1, h = 1}})
        end
        marks[#marks + 1] = CenterContainer:new{dimen = Geom:new{w = cell_w, h = mark_h}, mark}
        labels[#labels + 1] = Ui.textbox(DASH_WEEKDAY[index], cell_w, label_h,
            face("smallinfofont", 8.1, 10.9, 6.8), {
                bold = true, alignment = "center", halign = "center", fgcolor = Blitbuffer.COLOR_BLACK,
            })
        if index < 7 then
            marks[#marks + 1] = HorizontalSpan:new{width = gap}
            labels[#labels + 1] = HorizontalSpan:new{width = gap}
        end
    end
    return VerticalGroup:new{align = "left", marks, labels}
end

local function dashboard_stats_card(title, stats, width, height, callback, expanded, body_callback)
    stats = type(stats) == "table" and stats or {}
    local pad = math.max(UiScale.dp(5, 4, 8), math.floor(math.min(width, height) * .025))
    local inner_w = math.max(1, width - pad * 2)
    local inner_h = math.max(1, height - pad * 2)
    local title_h = math.max(UiScale.dp(20, 18, 28), math.floor(inner_h * .17))
    local caption_h = math.max(UiScale.dp(17, 15, 23), math.floor(inner_h * .13))
    local main_h = math.max(UiScale.dp(30, 27, 42), math.floor(inner_h * .25))
    local secondary_h = math.max(UiScale.dp(18, 16, 25), math.floor(inner_h * .15))
    local checks_h = math.max(1, inner_h - title_h - caption_h - main_h - secondary_h)

    local available = stats.available ~= false and tonumber(stats.total_seconds) ~= nil
    local main_text = available and dashboard_duration(stats.total_seconds) or "--"
    local caption = available and "本周阅读" or tostring(stats.message or "暂无阅读数据")
    local secondary = ""
    if available then
        if tostring(stats.kind or "") == "local" then
            secondary = "今日 " .. dashboard_short_duration(stats.today_seconds or 0)
            if tonumber(stats.today_pages) then secondary = secondary .. " · " .. tostring(math.floor(stats.today_pages + .5)) .. "页" end
            if expanded==true then
                if tonumber(stats.average_seconds) then secondary = secondary .. " · 日均 " .. dashboard_short_duration(stats.average_seconds) end
                if tonumber(stats.read_days) then secondary = secondary .. " · 本周 " .. tostring(math.floor(stats.read_days + .5)) .. "天" end
            end
        else
            secondary = "今日 " .. dashboard_short_duration(stats.today_seconds or 0)
            if tonumber(stats.average_seconds) then secondary = secondary .. " · 日均 " .. dashboard_short_duration(stats.average_seconds) end
            if expanded==true and tonumber(stats.read_days) then
                secondary = secondary .. " · 本周 " .. tostring(math.floor(stats.read_days + .5)) .. "天"
            end
        end
    end

    local body = VerticalGroup:new{align = "left",
        Ui.textbox(tostring(title or "阅读数据") .. " ›", inner_w, title_h,
            face("cfont", 10.5, 14.3, 8.9), {
                bold = true, alignment = "left", halign = "left", fgcolor = Blitbuffer.COLOR_BLACK,
                height_overflow_show_ellipsis = true,
            }),
        Ui.textbox(caption, inner_w, caption_h,
            face("smallinfofont", 8.8, 11.9, 7.4), {
                bold = true, alignment = "left", halign = "left", fgcolor = Blitbuffer.COLOR_BLACK,
                height_overflow_show_ellipsis = true,
            }),
        Ui.textbox(main_text, inner_w, main_h,
            face("cfont", 18.5, 24.5, 15.0), {
                bold = true, alignment = "left", halign = "left", fgcolor = Blitbuffer.COLOR_BLACK,
                height_overflow_show_ellipsis = true,
            }),
        Ui.textbox(secondary, inner_w, secondary_h,
            face("smallinfofont", 8.6, 11.6, 7.2), {
                bold = true, alignment = "left", halign = "left", fgcolor = Blitbuffer.COLOR_BLACK,
                height_overflow_show_ellipsis = true,
            }),
    }
    if available and checks_h >= UiScale.dp(25, 22, 34) then
        body[#body + 1] = dashboard_week_cells(stats, inner_w, checks_h)
    else
        body[#body + 1] = Widget:new{dimen = Geom:new{w = inner_w, h = checks_h}}
    end

    local card = fixed_frame(width, height, {
        bordersize = UiScale.line("thin"), radius = UiScale.radius(9, 6, 15),
        padding = pad, background = Blitbuffer.COLOR_WHITE, color = Blitbuffer.COLOR_GRAY,
    }, body)
    if type(body_callback) == "function" and type(callback) == "function" then
        -- 卡片分两个热区：标题「本地阅读 ›」仍进本地书架；
        -- 下面的时长/今日/打卡等数据区进阅读记录，不再整卡都跳本地书架。
        local root = OverlapGroup:new{dimen = Geom:new{w = width, h = height}, allow_mirroring = false}
        root[1] = card
        root[2] = tappable(width, math.max(1, pad + title_h),
            Widget:new{dimen = Geom:new{w = width, h = 1}}, callback)
        local body_y = pad + title_h
        root[3] = OffsetContainer:new{x_off = 0, y_off = body_y,
            tappable(width, math.max(1, height - body_y),
                Widget:new{dimen = Geom:new{w = width, h = 1}}, body_callback)}
        return root
    end
    return tappable(width, height, card, callback)
end

function HomeWidget:_build_sections(children, m, compact, mode)
    local build_static = mode ~= "section"
    local build_section = mode ~= "static"
    local x, y, w, gap = m.margin, m.body_y, m.content_w, m.gap
    local bottom = m.body_y + m.body_h
    local notice = (self.opts.alerts or {})[1] or self.opts.download_notice
    if notice then
        local h = math.max(42, math.min(52, math.floor(m.body_h * .07)))
        if build_static then self:_add(children, x, y, notice_strip(notice, w, h)) end
        y = y + h + gap
    end

    local action_h = math.max(UiScale.dp(58, 54, 76), math.min(UiScale.dp(76, 64, 86), math.floor(m.body_h * .070)))
    local actions = self.opts.home_actions or {}
    -- 没有分类页签时不要占位：以前空 tabs 仍留一行高度 + 缝隙，
    -- 表现就是「中部操作行下面空一大块才到我的书架」。
    local tabs_list = self.opts.tabs or {}
    local tabs_h = #tabs_list > 0
        and math.max(UiScale.dp(34, 31, 44), math.min(UiScale.dp(46, 37, 52), math.floor(m.body_h * .050)))
        or 0
    local shelf_subtabs = self.opts.shelf_subtabs or {}
    -- A second shelf-level selector is used by 本地书库 only. The root row is
    -- hidden when only one view is enabled; inside a child folder one compact
    -- breadcrumb row remains so the user can go back without leaving Home.
    local subtabs_h = #shelf_subtabs > 0
        and math.max(UiScale.dp(29, 26, 39), math.min(UiScale.dp(38, 32, 45), math.floor(m.body_h * .041)))
        or 0
    local books = self.opts.shelf_books or {}
    local title = tostring(self.opts.shelf_title or "")
    -- 标题行高度加大、上下留白更足：原来 title 行高偏小、字号偏细，
    -- 在 KPW3 上「我的书架」夹在操作栏和封面之间显得拥挤。加高后文字垂直居中，
    -- 视觉上和上下区域拉开距离；标题文字本身可点进书架页。
    local section_h = title ~= "" and math.max(UiScale.dp(28, 25, 38), math.min(UiScale.dp(36, 32, 46), math.floor(m.body_h * .040))) or 0

    if not m.portrait then
        if #actions > 0 and y + action_h < bottom then
            if build_static then self:_add(children, x, y, action_bar(actions, w, action_h)) end
            y = y + action_h + gap
        end
        local available_h = math.max(1, bottom - y)
        local hero_w = math.max(UiScale.dp(205, 180, 300), math.floor(w * .245))
        local dashboard_visible=self.opts.show_clock_card~=false
            or self.opts.show_weread_stats~=false or self.opts.show_local_stats~=false
        local dashboard_w = dashboard_visible and math.max(UiScale.dp(205, 180, 300), math.floor(w * .245)) or 0
        local dashboard_x = x + hero_w + gap
        local shelf_x = dashboard_x + (dashboard_visible and dashboard_w + gap or 0)
        local shelf_w = math.max(1, w - hero_w - (dashboard_visible and dashboard_w + gap * 2 or gap))
        if build_static then
            local shelf_sy = y + (tabs_h > 0 and (tabs_h + math.max(3, math.floor(gap * .35))) or 0)
            if subtabs_h > 0 then shelf_sy = shelf_sy + subtabs_h + math.max(2, math.floor(gap * .25)) end
            if section_h > 0 then shelf_sy = shelf_sy + section_h + math.max(4, math.floor(gap * .55)) end
            local shelf_footer_h = math.max(34, math.min(44, math.floor(available_h * .10)))
            local shelf_grid_h = math.max(1, bottom - shelf_sy - shelf_footer_h)
            local _, _, _, _, shelf_card_w, shelf_card_h = self:_grid_geometry(m, shelf_w, shelf_grid_h, #books, 2)
            local shelf_cover_w, shelf_cover_h = shelf_cover_target_size(shelf_card_w, shelf_card_h, 1.0)
            if self.opts.hero then
                self:_add(children, x, y, hero_card(self.opts.hero, hero_w, available_h, self.opts.hero.on_tap, compact,
                    self.opts.on_hold_book, shelf_cover_w, shelf_cover_h,self.opts.show_shelf_covers~=false))
            else
                self:_add(children, x, y, welcome_card(hero_w, available_h, self.opts.on_empty_account))
            end
            local dash_gap = math.max(UiScale.dp(3, 3, 6), math.floor(gap * .72))
            local outer_inset=home_card_outer_inset()
            local dashboard_y=y+outer_inset
            local dashboard_h=math.max(1,available_h-outer_inset*2)
            local show_weread=self.opts.show_weread_stats~=false
            local show_local=self.opts.show_local_stats~=false
            local stats_count=(show_weread and 1 or 0)+(show_local and 1 or 0)
            local show_clock=self.opts.show_clock_card~=false
            local clock_h=0
            self._dashboard_text_refs={}
            self._dashboard_card_slots={}
            self._dashboard_field_dimens={}
            if show_clock then
                clock_h=stats_count==0 and dashboard_h
                    or math.max(UiScale.dp(66,58,90),math.floor((dashboard_h-dash_gap*2)*.32))
                local clock_card,clock_refs=dashboard_clock_card(dashboard_w,clock_h,
                    self.opts.clock_text,self.opts.date_text)
                self:_add(children,dashboard_x,dashboard_y,clock_card)
                self._dashboard_text_refs={clock=clock_refs.time,date=clock_refs.date}
                self._dashboard_field_dimens.clock=Geom:new{x=dashboard_x,y=dashboard_y,w=dashboard_w,h=clock_h}
                self._dashboard_field_dimens.date=Geom:new{x=dashboard_x,y=dashboard_y,w=dashboard_w,h=clock_h}
            end
            if stats_count>0 then
                local stats_y=dashboard_y+(show_clock and clock_h+dash_gap or 0)
                local stats_total_h=math.max(1,dashboard_h-(show_clock and clock_h+dash_gap or 0))
                if stats_count==1 then
                    local title=show_weread and "微信读书" or "本地阅读"
                    local data=show_weread and self.opts.weread_stats or self.opts.local_stats
                    local callback=show_weread and self.opts.on_weread_stats or self.opts.on_local_stats
                    local card=dashboard_stats_card(title,data,dashboard_w,stats_total_h,callback,true,self.opts.on_weread_stats)
                    self:_add(children,dashboard_x,stats_y,card)
                    local slot_key=show_weread and "weread" or "local_stats"
                    self._dashboard_card_slots[slot_key]={parent=children,index=#children,x=dashboard_x,y=stats_y,w=dashboard_w,h=stats_total_h,title=title,callback=callback,expanded=true}
                    self._dashboard_field_dimens[slot_key]=Geom:new{x=dashboard_x,y=stats_y,w=dashboard_w,h=stats_total_h}
                else
                    local stats_h=math.max(1,math.floor((stats_total_h-dash_gap)/2))
                    local final_stats_h=math.max(1,stats_total_h-dash_gap-stats_h)
                    local weread_card=dashboard_stats_card("微信读书",self.opts.weread_stats,dashboard_w,stats_h,self.opts.on_weread_stats)
                    self:_add(children,dashboard_x,stats_y,weread_card)
                    self._dashboard_card_slots.weread={parent=children,index=#children,x=dashboard_x,y=stats_y,w=dashboard_w,h=stats_h,title="微信读书",callback=self.opts.on_weread_stats}
                    self._dashboard_field_dimens.weread=Geom:new{x=dashboard_x,y=stats_y,w=dashboard_w,h=stats_h}
                    local local_y=stats_y+stats_h+dash_gap
                    local local_card=dashboard_stats_card("本地阅读",self.opts.local_stats,dashboard_w,final_stats_h,self.opts.on_local_stats,false,self.opts.on_weread_stats)
                    self:_add(children,dashboard_x,local_y,local_card)
                    self._dashboard_card_slots.local_stats={parent=children,index=#children,x=dashboard_x,y=local_y,w=dashboard_w,h=final_stats_h,title="本地阅读",callback=self.opts.on_local_stats}
                    self._dashboard_field_dimens.local_stats=Geom:new{x=dashboard_x,y=local_y,w=dashboard_w,h=final_stats_h}
                end
            end
        end
        self.section_dimen = Geom:new{x = shelf_x, y = y, w = shelf_w, h = available_h}
        if build_section then
            self:_add(children, shelf_x, y, category_tabs(self.opts.tabs, shelf_w, tabs_h, self.opts.on_shelf_all))
            local sy = y + tabs_h + math.max(3, math.floor(gap * .35))
            if subtabs_h > 0 then
                self:_add(children, shelf_x, sy, category_tabs(shelf_subtabs, shelf_w, subtabs_h, nil))
                sy = sy + subtabs_h + math.max(2, math.floor(gap * .25))
            end
            if section_h > 0 then
                self:_add(children, shelf_x, sy, section_header(title, shelf_w, section_h, self.opts.on_shelf_filter, self.opts.on_shelf_source, self.opts.shelf_filter_label, self.opts.on_shelf_title, self.opts.shelf_total or #books))
                sy = sy + section_h + math.max(4, math.floor(gap * .55))
            end
            local footer_h = math.max(34, math.min(44, math.floor(available_h * .10)))
            local grid_h = math.max(1, bottom - sy - footer_h)
            if #books > 0 then
                self:_render_grid(children, m, shelf_x, sy, shelf_w, grid_h, books, self.opts.on_open_book, self.opts.on_hold_book, 2)
            else
                self:_add(children, shelf_x, sy, empty_section(shelf_w, grid_h, self.opts.empty_text or "暂时没有内容", self.opts.on_shelf_all))
            end
            self:_add(children, shelf_x, bottom - footer_h, page_footer(shelf_w, footer_h, self.opts.shelf_page, self.opts.shelf_pages, self.opts.on_shelf_page or function() end))
        end
        return
    end

    local dashboard_visible = self.opts.show_clock_card~=false
        or self.opts.show_weread_stats~=false or self.opts.show_local_stats~=false
    -- If all dashboard cards are hidden, restore the pre-dashboard full-width
    -- compact hero. The reclaimed vertical space belongs to the bookshelf.
    local hero_h
    if not dashboard_visible then
        local has_description = self.opts.hero
            and U.trim(tostring(self.opts.hero.description or self.opts.hero.intro or self.opts.hero.summary or '')) ~= ''
        local ratio = has_description and .245 or .205
        hero_h = compact
            and math.max(UiScale.dp(190, 180, 245), math.min(UiScale.dp(250, 220, 285), math.floor(m.body_h * ratio)))
            or math.max(UiScale.dp(220, 205, 300), math.min(UiScale.dp(290, 265, 340), math.floor(m.body_h * ratio)))
    else
        hero_h = compact
            and math.max(UiScale.dp(238, 215, 292), math.min(UiScale.dp(315, 276, 350), math.floor(m.body_h * .26)))
            -- 详情行从三行变五行、字号也放大后，卡片高度跟着抬高一点，
            -- 否则简介只能剩两行（简介高度是「卡片剩余空间」，不会自己长）。
            or math.max(UiScale.dp(314, 272, 356), math.min(UiScale.dp(372, 326, 410), math.floor(m.body_h * .32)))
    end
    if y + hero_h < bottom then
        if build_static then
            local hero_w = dashboard_visible
                and math.max(UiScale.dp(250, 215, 350), math.floor((w - gap) * .50)) or w
            local dashboard_x = x + hero_w + gap
            local dashboard_w = math.max(1, w - hero_w - gap)
            local shelf_y = y + hero_h + gap
            if #actions > 0 and shelf_y + action_h < bottom then shelf_y = shelf_y + action_h + gap end
            if shelf_y + tabs_h < bottom then shelf_y = shelf_y + tabs_h + math.max(3, math.floor(gap * .35)) end
            if subtabs_h > 0 and shelf_y + subtabs_h < bottom then shelf_y = shelf_y + subtabs_h + math.max(2, math.floor(gap * .25)) end
            if section_h > 0 and shelf_y + section_h < bottom then shelf_y = shelf_y + section_h + math.max(4, math.floor(gap * .55)) end
            local shelf_footer_h = math.max(36, math.min(48, math.floor(m.body_h * .045)))
            local shelf_grid_h = math.max(1, bottom - shelf_y - shelf_footer_h)
            local _, _, _, _, shelf_card_w, shelf_card_h = self:_grid_geometry(m, w, shelf_grid_h, #books, 2)
            local shelf_cover_w, shelf_cover_h = shelf_cover_target_size(shelf_card_w, shelf_card_h, 1.0)
            if self.opts.hero then
                if dashboard_visible then
                    self:_add(children, x, y, hero_card(self.opts.hero, hero_w, hero_h, self.opts.hero.on_tap, compact,
                        self.opts.on_hold_book, shelf_cover_w, shelf_cover_h,self.opts.show_shelf_covers~=false))
                else
                    self:_add(children, x, y, hero_card_classic(self.opts.hero, hero_w, hero_h,
                        self.opts.hero.on_tap, self.opts.on_hold_book, self.opts.show_shelf_covers~=false,
                        self.opts.embedded_stats_mode or 'both',self.opts.weread_stats,self.opts.local_stats,
                        self.opts.on_weread_stats,self.opts.on_local_stats))
                end
            else
                self:_add(children, x, y, welcome_card(hero_w, hero_h, self.opts.on_empty_account))
            end

            local dash_gap = math.max(UiScale.dp(3, 3, 6), math.floor(gap * .72))
            -- beta.26: the visible dashboard uses the same top/bottom inset as
            -- the recent-reading frame, so both outer borders align exactly.
            local outer_inset=home_card_outer_inset()
            local dashboard_y=y+outer_inset
            local dashboard_h=math.max(1,hero_h-outer_inset*2)
            local show_weread=self.opts.show_weread_stats~=false
            local show_local=self.opts.show_local_stats~=false
            local stats_count=(show_weread and 1 or 0)+(show_local and 1 or 0)
            local show_clock=self.opts.show_clock_card~=false
            local clock_h=0
            self._dashboard_text_refs={}
            self._dashboard_card_slots={}
            self._dashboard_field_dimens={}
            if show_clock then
                clock_h=stats_count==0 and dashboard_h
                    or math.max(UiScale.dp(68,60,92),math.floor((dashboard_h-dash_gap)*.29))
                local clock_card,clock_refs=dashboard_clock_card(dashboard_w,clock_h,
                    self.opts.clock_text,self.opts.date_text)
                self:_add(children,dashboard_x,dashboard_y,clock_card)
                self._dashboard_text_refs={clock=clock_refs.time,date=clock_refs.date}
                self._dashboard_field_dimens.clock=Geom:new{x=dashboard_x,y=dashboard_y,w=dashboard_w,h=clock_h}
                self._dashboard_field_dimens.date=Geom:new{x=dashboard_x,y=dashboard_y,w=dashboard_w,h=clock_h}
            end
            if stats_count>0 then
                local stats_y=dashboard_y+(show_clock and clock_h+dash_gap or 0)
                local stats_h=math.max(1,dashboard_h-(show_clock and clock_h+dash_gap or 0))
                if stats_count==1 then
                    local title=show_weread and "微信读书" or "本地阅读"
                    local data=show_weread and self.opts.weread_stats or self.opts.local_stats
                    local callback=show_weread and self.opts.on_weread_stats or self.opts.on_local_stats
                    local card=dashboard_stats_card(title,data,dashboard_w,stats_h,callback,true,self.opts.on_weread_stats)
                    self:_add(children,dashboard_x,stats_y,card)
                    local slot_key=show_weread and "weread" or "local_stats"
                    self._dashboard_card_slots[slot_key]={parent=children,index=#children,x=dashboard_x,y=stats_y,w=dashboard_w,h=stats_h,title=title,callback=callback,expanded=true}
                    self._dashboard_field_dimens[slot_key]=Geom:new{x=dashboard_x,y=stats_y,w=dashboard_w,h=stats_h}
                else
                    local pair_gap=dash_gap
                    local weread_w=math.max(1,math.floor((dashboard_w-pair_gap)/2))
                    local local_w=math.max(1,dashboard_w-pair_gap-weread_w)
                    local local_x=dashboard_x+weread_w+pair_gap
                    local weread_card=dashboard_stats_card("微信读书",self.opts.weread_stats,weread_w,stats_h,self.opts.on_weread_stats)
                    self:_add(children,dashboard_x,stats_y,weread_card)
                    self._dashboard_card_slots.weread={parent=children,index=#children,x=dashboard_x,y=stats_y,w=weread_w,h=stats_h,title="微信读书",callback=self.opts.on_weread_stats}
                    self._dashboard_field_dimens.weread=Geom:new{x=dashboard_x,y=stats_y,w=weread_w,h=stats_h}
                    local local_card=dashboard_stats_card("本地阅读",self.opts.local_stats,local_w,stats_h,self.opts.on_local_stats,false,self.opts.on_weread_stats)
                    self:_add(children,local_x,stats_y,local_card)
                    self._dashboard_card_slots.local_stats={parent=children,index=#children,x=local_x,y=stats_y,w=local_w,h=stats_h,title="本地阅读",callback=self.opts.on_local_stats}
                    self._dashboard_field_dimens.local_stats=Geom:new{x=local_x,y=stats_y,w=local_w,h=stats_h}
                end
            end
        end
        y = y + hero_h + gap
    end
    if #actions > 0 and y + action_h < bottom then
        if build_static then self:_add(children, x, y, action_bar(actions, w, action_h)) end
        y = y + action_h + gap
    end
    self.section_dimen = Geom:new{x = x, y = y, w = w, h = math.max(1, bottom - y)}
    if not build_section then return end
    if tabs_h > 0 and y + tabs_h < bottom then
        self:_add(children, x, y, category_tabs(self.opts.tabs, w, tabs_h, self.opts.on_shelf_all))
        y = y + tabs_h + math.max(3, math.floor(gap * .35))
    end
    if subtabs_h > 0 and y + subtabs_h < bottom then
        self:_add(children, x, y, category_tabs(shelf_subtabs, w, subtabs_h, nil))
        y = y + subtabs_h + math.max(2, math.floor(gap * .25))
    end
    if section_h > 0 and y + section_h < bottom then
        self:_add(children, x, y, section_header(title, w, section_h, self.opts.on_shelf_filter, self.opts.on_shelf_source, self.opts.shelf_filter_label, self.opts.on_shelf_title, self.opts.shelf_total or #books))
        y = y + section_h + math.max(4, math.floor(gap * .55))
    end
    local footer_h = math.max(36, math.min(48, math.floor(m.body_h * .045)))
    local grid_h = math.max(1, bottom - y - footer_h)
    if #books > 0 then
        self:_render_grid(children, m, x, y, w, grid_h, books, self.opts.on_open_book, self.opts.on_hold_book, 2)
    else
        self:_add(children, x, y, empty_section(w, grid_h, self.opts.empty_text or "暂时没有内容", self.opts.on_shelf_all))
    end
    self:_add(children, x, bottom - footer_h, page_footer(w, footer_h, self.opts.shelf_page, self.opts.shelf_pages, self.opts.on_shelf_page or function() end))
end

function HomeWidget:_section_cache_id(opts)
    opts=opts or self.opts or {}
    local key=tostring(opts.section_cache_key or "")
    local revision=tostring(opts.section_revision or "")
    if key=="" or revision=="" then return nil end
    return key.."|"..revision
end

function HomeWidget:_clear_inactive_section_cache()
    local cache=self._section_layer_cache
    if type(cache)~="table" then return end
    for _,entry in pairs(cache) do
        local layer=type(entry)=="table" and entry.layer or nil
        if layer and layer~=self._section_layer and layer.free then pcall(layer.free,layer) end
    end
    self._section_layer_cache=nil
    self._section_cache_clock=0
end

function HomeWidget:_remember_section_layer(cache_id,layer,region,slots)
    if not cache_id or not layer then return end
    self._section_layer_cache=type(self._section_layer_cache)=="table" and self._section_layer_cache or {}
    -- One logical view keeps only its newest revision. Cover/progress/header
    -- mutations must not accumulate whole rendered Home layers.
    local logical=tostring(cache_id):match("^(.*)|[^|]+$") or tostring(cache_id)
    for id,entry in pairs(self._section_layer_cache) do
        local other=tostring(id):match("^(.*)|[^|]+$") or tostring(id)
        if id~=cache_id and other==logical then
            self._section_layer_cache[id]=nil
            if entry.layer and entry.layer~=self._section_layer and entry.layer.free then pcall(entry.layer.free,entry.layer) end
        end
    end
    self._section_cache_clock=(tonumber(self._section_cache_clock) or 0)+1
    self._section_layer_cache[cache_id]={
        layer=layer,region=region and region:copy() or nil,slots=slots,used=self._section_cache_clock,
    }
    local count=0
    for _ in pairs(self._section_layer_cache) do count=count+1 end
    -- 每层缓存是一整块屏幕大小的图层（1072x1448 @32bpp ≈ 6MB），
    -- 低内存设备只保留当前节，切节时重排一次换取内存。
    local max_layers=math.max(1,tonumber(Memory.section_cache_layers()) or tonumber(Config.HOME_SECTION_CACHE_LAYERS) or 3)
    while count>max_layers do
        local oldest_id,oldest_entry
        for id,entry in pairs(self._section_layer_cache) do
            if entry.layer~=self._section_layer
                and (not oldest_entry or (tonumber(entry.used) or 0)<(tonumber(oldest_entry.used) or 0)) then
                oldest_id,oldest_entry=id,entry
            end
        end
        if not oldest_id then break end
        self._section_layer_cache[oldest_id]=nil
        if oldest_entry.layer and oldest_entry.layer.free then pcall(oldest_entry.layer.free,oldest_entry.layer) end
        count=count-1
    end
end

function HomeWidget:_rebuild()
    self:_clear_inactive_section_cache()
    UiScale.setDisplayMode(self.opts and self.opts.display_size or "standard")
    local m = self:_metrics()
    self._last_screen_w, self._last_screen_h = m.sw, m.sh
    self._last_rotation = Screen.getRotationMode and Screen:getRotationMode() or nil
    self._metrics_cache = m
    self.dimen = Geom:new{x = 0, y = 0, w = m.sw, h = m.sh}
    self.header_dimen = Geom:new{x = 0, y = 0, w = m.sw, h = math.min(m.sh, m.body_y)}
    self.content_dimen = Geom:new{x = 0, y = m.body_y, w = m.sw, h = math.max(1, m.sh - m.body_y)}
    self.section_dimen = self.content_dimen:copy()
    self:_register_top_swipe(m)
    local children = OverlapGroup:new{dimen = self.dimen:copy(), allow_mirroring = false}
    children[#children + 1] = background(m.sw, m.sh)
    self:_build_header(children, m)
    local compact = tostring(self.opts.layout_style or "standard") == "compact"
    local static_body_layer = OverlapGroup:new{dimen = self.dimen:copy(), allow_mirroring = false}
    self:_build_sections(static_body_layer, m, compact, "static")
    children[#children + 1] = static_body_layer
    self._static_body_layer = static_body_layer
    self._static_body_layer_index = #children
    local section_layer = OverlapGroup:new{dimen = self.dimen:copy(), allow_mirroring = false}
    self._building_shelf_slots={}
    self:_build_sections(section_layer, m, compact, "section")
    local section_slots=self._building_shelf_slots
    self._building_shelf_slots=nil
    children[#children + 1] = section_layer
    self._section_layer = section_layer
    self._section_book_slots=section_slots
    self._section_layer_index = #children
    self:_remember_section_layer(self:_section_cache_id(self.opts),section_layer,self.section_dimen,section_slots)
    local previous = self[1]
    self[1] = children
    if previous and previous ~= children and previous.free then pcall(previous.free, previous) end
end

-- KOReader may execute delayed Home dirty callbacks after a dialog has
-- appeared. A lower home widget must never repaint over a foreground modal.
local function foreground_over_home(home)
    local stack=UIManager._window_stack or {}
    local home_index=nil
    for index,window in ipairs(stack) do
        if window and window.widget==home then home_index=index;break end
    end
    if not home_index then return false end
    for index=home_index+1,#stack do
        local widget=stack[index] and stack[index].widget
        if widget and widget._miuread_modal_surface==true then return true end
    end
    return false
end

function HomeWidget:_mark_dirty(kind, previous_region)
    if foreground_over_home(self) then
        -- Keep just one coalesced retry. The live Home layer may continue
        -- updating data in the meantime; repaint only after dialogs close.
        if not self._miu_occluded_dirty_task then
            local task
            task=function()
                if self._miu_closed or self._miu_occluded_dirty_task~=task then return end
                self._miu_occluded_dirty_task=nil
                self:_mark_dirty("page")
            end
            self._miu_occluded_dirty_task=task
            UIManager:scheduleIn(.35,task)
        end
        return
    end
    local region
    if kind == "section" then region = self.section_dimen
    elseif kind == "header" then region = self.header_dimen
    elseif kind == "content" then region = self.content_dimen
    elseif kind == "page" then region = self.dimen
    else
        UIManager:setDirty(self, "full")
        return
    end
    if previous_region and region then region = previous_region:combine(region)
    else region = region or previous_region end
    if region then
        local safety=UiScale.dp(4,3,7)
        local x=math.max(0,(region.x or 0)-safety)
        local y=math.max(0,(region.y or 0)-safety)
        local right=math.min(Screen:getWidth(),(region.x or 0)+(region.w or 1)+safety)
        local bottom=math.min(Screen:getHeight(),(region.y or 0)+(region.h or 1)+safety)
        region=Geom:new{x=x,y=y,w=math.max(1,right-x),h=math.max(1,bottom-y)}
        if kind=="section" then
            -- First surface uses the normal UI waveform so tab/source/page
            -- switching is responsive. A coalesced full cleanup runs only after
            -- the user stops switching, preserving final e-ink quality.
            UIManager:setDirty(self,function() return "ui",region end)
            local clean_region=region:copy()
            -- 低内存档（KPW3 等）用更长的补刷窗口：快速连切多个页签时把多次
            -- full 补刷合并成一次，少一次黑闪；补刷本身保留以清残影。
            local clean_delay=math.max(.8, Memory.is_low()
                and (tonumber(Config.HOME_SECTION_CLEAN_REFRESH_DELAY_LOW) or 5.0)
                or (tonumber(Config.HOME_SECTION_CLEAN_REFRESH_DELAY) or 2.8))
            local task=function()
                if self._miu_closed then return end
                self._section_clean_refresh_task=nil
                if self._miu_input_suspended==true or self._miu_device_suspended==true then return end
                if foreground_over_home(self) then
                    -- Defer the full waveform rather than corrupt the modal.
                    self:_mark_dirty("page")
                    return
                end
                UIManager:setDirty(self,function() return "full",clean_region end)
                logger.info("[MiuRead][HomeSwitchPerf] quality cleanup","delay_ms=",tostring(math.floor(clean_delay*1000+.5)))
            end
            self._section_clean_refresh_task=task
            -- 同一视图快速连切页签时，只有最后一次的「补一次全刷」需要保留。
            -- 统一交给 Repaint.debounce，连撤销次数一起记进 stats。
            Repaint.debounce("home.clean." .. tostring(self), clean_delay, task)
        else
            UIManager:setDirty(self,function() return "ui",region end)
        end
    else
        UIManager:setDirty(self, "full")
    end
end

function HomeWidget:update(opts, refresh_kind)
    local previous_region
    if refresh_kind == "section" and self.section_dimen then previous_region = self.section_dimen:copy()
    elseif refresh_kind == "header" and self.header_dimen then previous_region = self.header_dimen:copy()
    elseif refresh_kind == "content" and self.content_dimen then previous_region = self.content_dimen:copy()
    elseif refresh_kind == "page" and self.dimen then previous_region = self.dimen:copy() end
    self.opts = opts or self.opts or {}
    if type(self.opts.on_interaction)=="function" then
        self._miu_resume_interaction_callback=self.opts.on_interaction
    end
    self:_rebuild()
    self:_mark_dirty(refresh_kind or "full", previous_region)
    return self
end

function HomeWidget:updateHeader(fields)
    fields=type(fields)=="table" and fields or {}
    self.opts=self.opts or {}
    if fields.bluetooth_visible~=nil and (self.opts.bluetooth_visible==true)~=(fields.bluetooth_visible==true) then
        self.opts.bluetooth_visible=fields.bluetooth_visible==true
        if fields.bluetooth_text~=nil then self.opts.bluetooth_text=tostring(fields.bluetooth_text or "") end
        if self.opts.header_visible~=false and not (self.opts.header_items and self.opts.header_items.bluetooth==false) then
            return self:update(self.opts,"header")
        end
    end
    if fields.wifi_icon~=nil and fields.wifi_icon~=self.opts.wifi_icon then
        self.opts.wifi_icon=fields.wifi_icon
        if self.opts.header_visible~=false and not (self.opts.header_items and self.opts.header_items.wifi==false) then
            return self:update(self.opts,"header")
        end
    end
    local refs=type(self._header_text_refs)=="table" and self._header_text_refs or {}
    local dimens=type(self._header_field_dimens)=="table" and self._header_field_dimens or {}
    local mapping={
        account_name={ref="account",default="未登录"},
        sync_text={ref="sync",default="已连接"},
        battery_text={ref="battery",default="--%"},
        time_text={ref="time",default="--:--"},
    }
    if fields.wifi_text~=nil then self.opts.wifi_text=fields.wifi_text end
    if fields.bluetooth_text~=nil then self.opts.bluetooth_text=fields.bluetooth_text end
    local changed_region
    local changed=false
    local fallback=false
    for key,spec in pairs(mapping) do
        if fields[key]~=nil then
            local value=tostring(fields[key] or "")
            local display=value~="" and value or spec.default
            if tostring(self.opts[key] or "")~=value then
                self.opts[key]=value
                changed=true
                local ref=refs[spec.ref]
                if ref and type(ref.setText)=="function" then
                    ref:setText(display)
                    local region=dimens[spec.ref]
                    if region then changed_region=changed_region and changed_region:combine(region) or region:copy() end
                else
                    local items=self.opts.header_items
                    if self.opts.header_visible~=false and not (type(items)=="table" and items[spec.ref]==false) then
                        fallback=true
                    end
                end
            end
        end
    end
    if not changed then return true end
    if fallback and self.opts.header_visible~=false then return self:update(self.opts,"header") end
    if not changed_region then return true end
    local safety=UiScale.dp(3,2,5)
    local x=math.max(0,(changed_region.x or 0)-safety)
    local y=math.max(0,(changed_region.y or 0)-safety)
    local right=math.min(Screen:getWidth(),(changed_region.x or 0)+(changed_region.w or 1)+safety)
    local bottom=math.min(Screen:getHeight(),(changed_region.y or 0)+(changed_region.h or 1)+safety)
    local region=Geom:new{x=x,y=y,w=math.max(1,right-x),h=math.max(1,bottom-y)}
    UIManager:setDirty(self,function() return "ui",region end)
    return true
end

function HomeWidget:updateDashboard(fields)
    fields=type(fields)=="table" and fields or {}
    self.opts=self.opts or {}
    local refs=type(self._dashboard_text_refs)=="table" and self._dashboard_text_refs or {}
    local dimens=type(self._dashboard_field_dimens)=="table" and self._dashboard_field_dimens or {}
    local changed_region
    local changed=false
    local fallback=false

    local text_mapping={
        clock_text={ref="clock",default="--:--"},
        date_text={ref="date",default=""},
    }
    for key,spec in pairs(text_mapping) do
        if fields[key]~=nil then
            local value=tostring(fields[key] or "")
            local display=value~="" and value or spec.default
            if tostring(self.opts[key] or "")~=value then
                self.opts[key]=value
                changed=true
                local ref=refs[spec.ref]
                if ref and type(ref.setText)=="function" then
                    ref:setText(display)
                    local region=dimens[spec.ref]
                    if region then changed_region=changed_region and changed_region:combine(region) or region:copy() end
                else
                    fallback=true
                end
            end
        end
    end

    -- Statistics cards contain independent check-in cells, so updating only a
    -- TextWidget is no longer enough. Replace just the relevant card in the
    -- static layer; the recent-reading cover and shelf stay untouched.
    local slots=type(self._dashboard_card_slots)=="table" and self._dashboard_card_slots or {}
    local card_fields={weread_stats="weread",local_stats="local_stats"}
    for key,slot_key in pairs(card_fields) do
        if fields[key]~=nil then
            self.opts[key]=fields[key]
            changed=true
            local slot=slots[slot_key]
            if slot and slot.parent and slot.index and slot.w and slot.h then
                local card=dashboard_stats_card(slot.title,fields[key],slot.w,slot.h,slot.callback,
                    slot.expanded==true,self.opts.on_weread_stats)
                local old=slot.parent[slot.index]
                slot.parent[slot.index]=OffsetContainer:new{x_off=slot.x,y_off=slot.y,card}
                if old and old~=slot.parent[slot.index] and old.free then pcall(old.free,old) end
                local region=dimens[slot_key]
                if region then changed_region=changed_region and changed_region:combine(region) or region:copy() end
            else
                local visible=(slot_key=="weread" and self.opts.show_weread_stats~=false)
                    or (slot_key=="local_stats" and self.opts.show_local_stats~=false)
                if visible then fallback=true end
            end
        end
    end

    if not changed then return true end
    local mode=tostring(self.opts.embedded_stats_mode or 'both')
    local classic=self.opts.show_clock_card==false and self.opts.show_weread_stats==false
        and self.opts.show_local_stats==false
    if classic and mode~='none' and (fields.weread_stats~=nil or fields.local_stats~=nil) then
        -- updateHero reuses the same static geometry; no extra dashboard slot.
        return self:updateHero(self.opts.hero)
    end
    if fallback or not changed_region then return self:update(self.opts,"content") end
    local safety=UiScale.dp(3,2,5)
    local x=math.max(0,(changed_region.x or 0)-safety)
    local y=math.max(0,(changed_region.y or 0)-safety)
    local right=math.min(Screen:getWidth(),(changed_region.x or 0)+(changed_region.w or 1)+safety)
    local bottom=math.min(Screen:getHeight(),(changed_region.y or 0)+(changed_region.h or 1)+safety)
    local region=Geom:new{x=x,y=y,w=math.max(1,right-x),h=math.max(1,bottom-y)}
    UIManager:setDirty(self,function() return "ui",region end)
    return true
end

function HomeWidget:updateSection(opts)
    local started=os.clock()
    opts = opts or {}
    self.opts.tabs = opts.tabs or self.opts.tabs
    self.opts.shelf_subtabs = opts.shelf_subtabs or {}
    self.opts.shelf_title = opts.shelf_title or self.opts.shelf_title
    self.opts.shelf_books = opts.shelf_books or {}
    if opts.shelf_total ~= nil then self.opts.shelf_total = opts.shelf_total end
    self.opts.empty_text = opts.empty_text or self.opts.empty_text
    self.opts.on_open_book = opts.on_open_book or self.opts.on_open_book
    self.opts.on_hold_book = opts.on_hold_book or self.opts.on_hold_book
    self.opts.home_actions = opts.home_actions or self.opts.home_actions
    if opts.on_shelf_all ~= nil then self.opts.on_shelf_all = opts.on_shelf_all end
    if opts.on_shelf_filter ~= nil then self.opts.on_shelf_filter = opts.on_shelf_filter end
    if opts.on_shelf_source ~= nil then self.opts.on_shelf_source = opts.on_shelf_source end
    if opts.on_shelf_title ~= nil then self.opts.on_shelf_title = opts.on_shelf_title end
    if opts.shelf_filter_label ~= nil then self.opts.shelf_filter_label = opts.shelf_filter_label end
    self.opts.on_shelf_page = opts.on_shelf_page or self.opts.on_shelf_page
    self.opts.shelf_page = opts.shelf_page or self.opts.shelf_page
    self.opts.shelf_pages = opts.shelf_pages or self.opts.shelf_pages
    self.opts.section_cache_key = opts.section_cache_key or self.opts.section_cache_key
    self.opts.section_revision = opts.section_revision or self.opts.section_revision

    local m = self._metrics_cache
    local root = self[1]
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    if not m or not root or sw ~= self._last_screen_w or sh ~= self._last_screen_h
        or not self._section_layer_index then
        return self:update(self.opts, "section")
    end
    local previous_region = self.section_dimen and self.section_dimen:copy() or nil
    local cache_id=self:_section_cache_id(self.opts)
    local cache=type(self._section_layer_cache)=="table" and self._section_layer_cache or {}
    local cached=cache_id and cache[cache_id] or nil
    local section_layer=cached and cached.layer or nil
    local cache_hit=section_layer~=nil
    local section_slots
    if not section_layer then
        section_layer = OverlapGroup:new{dimen = self.dimen:copy(), allow_mirroring = false}
        self._building_shelf_slots={}
        self:_build_sections(section_layer, m, tostring(self.opts.layout_style or "standard") == "compact", "section")
        section_slots=self._building_shelf_slots
        self._building_shelf_slots=nil
        self:_remember_section_layer(cache_id,section_layer,self.section_dimen,section_slots)
    else
        section_slots=cached.slots
        if cached.region then
            self.section_dimen=cached.region:copy()
            self._section_cache_clock=(tonumber(self._section_cache_clock) or 0)+1
            cached.used=self._section_cache_clock
        end
    end
    local old = root[self._section_layer_index]
    root[self._section_layer_index] = section_layer
    self._section_layer = section_layer
    self._section_book_slots=section_slots
    -- Old layers stay alive in the bounded cache. They are freed on eviction,
    -- full rebuild or home close, so switching back does not recreate covers.
    self:_mark_dirty("section", previous_region)
    logger.info("[MiuRead][HomeSwitch] layer",
        "key=",tostring(cache_id or "none"),"cache_hit=",tostring(cache_hit),
        "ms=",tostring(math.floor((os.clock()-started)*1000+.5)))
    logger.info("[MiuRead][HomeSwitchPerf] section patched",
        "cache_hit=",tostring(cache_hit),"cards=",tostring(#(self.opts.shelf_books or {})),
        "cpu_ms=",tostring(math.floor((os.clock()-started)*1000+.5)),"refresh=ui_then_full")
    return self
end


function HomeWidget:updateHero(hero)
    self.opts = self.opts or {}
    self.opts.hero = hero
    local m = self._metrics_cache
    local root = self[1]
    if not m or not root or not self._static_body_layer_index
        or Screen:getWidth() ~= self._last_screen_w or Screen:getHeight() ~= self._last_screen_h then
        return self:update(self.opts, "content")
    end
    local previous_region = self.content_dimen and self.content_dimen:copy() or nil
    local previous_section = self.section_dimen and self.section_dimen:copy() or nil
    local layer = OverlapGroup:new{dimen = self.dimen:copy(), allow_mirroring = false}
    self:_build_sections(layer, m, tostring(self.opts.layout_style or "standard") == "compact", "static")
    local current_section = self.section_dimen and self.section_dimen:copy() or nil
    local same_geometry = previous_section and current_section
        and previous_section.x == current_section.x and previous_section.y == current_section.y
        and previous_section.w == current_section.w and previous_section.h == current_section.h
    if not same_geometry then
        if layer.free then pcall(layer.free, layer) end
        return self:update(self.opts, "content")
    end
    local old = root[self._static_body_layer_index]
    root[self._static_body_layer_index] = layer
    self._static_body_layer = layer
    if old and old ~= layer and old.free then pcall(old.free, old) end
    self:_mark_dirty("content", previous_region)
    return self
end

function HomeWidget:updateBook(book_id)
    local key=tostring(book_id or "")
    if key=="" then return false end
    -- The active layer is patched below. Only other cached layers containing
    -- this book need rebuilding; unrelated shelves keep their rendered cards.
    local cache=type(self._section_layer_cache)=="table" and self._section_layer_cache or {}
    for id,entry in pairs(cache) do
        if entry.layer~=self._section_layer and entry.slots and entry.slots[key] then
            cache[id]=nil
            if entry.layer and entry.layer.free then pcall(entry.layer.free,entry.layer) end
        end
    end
    local slots=type(self._section_book_slots)=="table" and self._section_book_slots or {}
    local slot=slots[key]
    if not slot or not slot.parent or not slot.index then return false end
    local book
    for _,candidate in ipairs(self.opts.shelf_books or {}) do
        if shelf_book_key(candidate)==key then book=candidate; break end
    end
    if not book then return false end
    local old=slot.parent[slot.index]
    local replacement=OffsetContainer:new{
        x_off=slot.x,y_off=slot.y,
        shelf_book_card(book,slot.w,slot.h,self.opts.on_open_book,self.opts.on_hold_book),
    }
    slot.parent[slot.index]=replacement
    slot.book=book
    if old and old~=replacement and old.free then pcall(old.free,old) end
    local safety=UiScale.dp(3,2,5)
    local x=math.max(0,slot.x-safety)
    local y=math.max(0,slot.y-safety)
    local right=math.min(Screen:getWidth(),slot.x+slot.w+safety)
    local bottom=math.min(Screen:getHeight(),slot.y+slot.h+safety)
    local region=Geom:new{x=x,y=y,w=math.max(1,right-x),h=math.max(1,bottom-y)}
    UIManager:setDirty(self,function() return "ui",region end)
    logger.info("[MiuRead][HomeBook] updated", "book=",key,"w=",tostring(slot.w),"h=",tostring(slot.h))
    return true
end

function HomeWidget:init()
    self.key_events = self.key_events or {}
    if Device:hasKeys() then
        if Device.input and Device.input.group and Device.input.group.Back then
            self.key_events.Back = {{Device.input.group.Back}}
        end
        self.key_events.Menu = {{"Menu"}}
        self.key_events.Home = {{"Home"}}
        if Device.input and Device.input.group then
            if Device.input.group.PgFwd then self.key_events.ShelfNext = {{Device.input.group.PgFwd}} end
            if Device.input.group.PgBack then self.key_events.ShelfPrevious = {{Device.input.group.PgBack}} end
        end
    end
    self:_rebuild()
end

function HomeWidget:onShelfNext()
    self:_notify_resume_interaction("page-next")
    if self.opts and self.opts.on_shelf_page then self.opts.on_shelf_page(1) end
    return true
end
function HomeWidget:onShelfPrevious()
    self:_notify_resume_interaction("page-previous")
    if self.opts and self.opts.on_shelf_page then self.opts.on_shelf_page(-1) end
    return true
end

function HomeWidget:onMenu()
    self:_notify_resume_interaction("menu")
    logger.info("[MiuRead][Home] physical menu")
    if self.opts and self.opts.on_menu then self.opts.on_menu() end
    return true
end
function HomeWidget:onBack()
    self:_notify_resume_interaction("back")
    if self.opts and self.opts.on_back then
        local ok,handled=pcall(self.opts.on_back)
        if ok and handled==true then
            logger.info("[MiuRead][Home] back handled by current section")
            return true
        end
    end
    -- The MiuRead home is the root page. Back must not leak to FileManager.
    logger.info("[MiuRead][Home] back consumed at root")
    return true
end
function HomeWidget:onHome()
    self:_notify_resume_interaction("home")
    logger.info("[MiuRead][Home] home consumed at root")
    return true
end

function HomeWidget:onSetDimensions()
    return self:_schedule_dimension_refresh()
end
function HomeWidget:_close_rotation_transients()
    local stack = UIManager._window_stack or {}
    for index = #stack, 1, -1 do
        local widget = stack[index] and stack[index].widget or nil
        if widget and widget ~= self and widget._miuread_transient == true
            and widget.name ~= "miuread_full_shelf"
            and UIManager:isWidgetShown(widget) then
            pcall(UIManager.close, UIManager, widget)
        end
    end
end

function HomeWidget:_capture_pending_dimensions()
    self._pending_screen_w=Screen:getWidth()
    self._pending_screen_h=Screen:getHeight()
    self._pending_rotation=Screen.getRotationMode and Screen:getRotationMode() or nil
    self._pending_dimension_refresh=true
    return true
end

function HomeWidget:_commit_pending_dimensions(force_rebuild)
    local sw,sh=Screen:getWidth(),Screen:getHeight()
    local rotation=Screen.getRotationMode and Screen:getRotationMode() or nil
    self._pending_screen_w,self._pending_screen_h=sw,sh
    self._pending_rotation=rotation
    local changed=force_rebuild==true or sw~=self._last_screen_w or sh~=self._last_screen_h
        or rotation~=self._last_rotation
    self._pending_dimension_refresh=false
    if not changed then return false end
    self:_close_rotation_transients()
    self:_clear_inactive_section_cache()
    self:_rebuild()
    return true
end

function HomeWidget:_schedule_dimension_refresh()
    self._dimension_refresh_generation = (tonumber(self._dimension_refresh_generation) or 0) + 1
    local generation = self._dimension_refresh_generation
    if self._dimension_refresh_task then
        UIManager:unschedule(self._dimension_refresh_task)
        self._dimension_refresh_task=nil
    end
    self:_capture_pending_dimensions()

    -- Parked Home and the lock-screen path must stay completely passive. The
    -- latest geometry is applied once, immediately before Home becomes active.
    if self._miu_input_suspended==true or self._miu_device_suspended==true then
        return true
    end

    local last_w,last_h,last_rotation,stable,attempts=nil,nil,nil,0,0
    local task
    task=function()
        if self._miu_closed or self._dimension_refresh_task~=task
            or generation ~= self._dimension_refresh_generation then return end
        if self._miu_input_suspended==true or self._miu_device_suspended==true then
            self._dimension_refresh_task=nil
            self:_capture_pending_dimensions()
            return
        end
        attempts=attempts+1
        local sw,sh=Screen:getWidth(),Screen:getHeight()
        local rotation=Screen.getRotationMode and Screen:getRotationMode() or nil
        if sw==last_w and sh==last_h and rotation==last_rotation then
            stable=stable+1
        else
            last_w,last_h,last_rotation,stable=sw,sh,rotation,0
        end
        if stable<2 and attempts<8 then
            UIManager:scheduleIn(.12,task)
            return
        end
        self._dimension_refresh_task=nil
        local changed=self:_commit_pending_dimensions(false)
        if changed then UIManager:setDirty(self,"full") end
        logger.info("[MiuRead][Rotation] home committed",
            "samples=",tostring(attempts),"changed=",tostring(changed),
            "size=",tostring(sw).."x"..tostring(sh),"rotation=",tostring(rotation))
    end
    self._dimension_refresh_task=task
    UIManager:scheduleIn(.30,task)
    return true
end
function HomeWidget:onScreenResize() return self:_schedule_dimension_refresh() end
function HomeWidget:onRotation() return self:_schedule_dimension_refresh() end

function HomeWidget:onCloseWidget()
    self._miu_closed = true
    self._dimension_refresh_generation=(tonumber(self._dimension_refresh_generation) or 0)+1
    if self._dimension_refresh_task then UIManager:unschedule(self._dimension_refresh_task); self._dimension_refresh_task=nil end
    if self._section_clean_refresh_task then UIManager:unschedule(self._section_clean_refresh_task); self._section_clean_refresh_task=nil end
    Repaint.cancel("home.clean." .. tostring(self))
    if self._miu_occluded_dirty_task then UIManager:unschedule(self._miu_occluded_dirty_task); self._miu_occluded_dirty_task=nil end
    self:_clear_inactive_section_cache()
    if live_widget == self then live_widget = nil end
    if self.opts and self.opts.on_close then pcall(self.opts.on_close, self) end
end

local HomeView = {}
local function stacked_home_widgets()
    local rows = {}
    for _, window in ipairs(UIManager._window_stack or {}) do
        local widget = window and window.widget or nil
        if widget and widget.name == "miuread_home" and not widget._miu_closed then rows[#rows + 1] = widget end
    end
    return rows
end
function HomeView.prune_duplicates()
    local rows = stacked_home_widgets()
    if #rows == 0 then
        if live_widget and (live_widget._miu_closed or not UIManager:isWidgetShown(live_widget)) then live_widget = nil end
        return 0
    end
    local keep = nil
    if live_widget and not live_widget._miu_closed and UIManager:isWidgetShown(live_widget) then keep = live_widget end
    if not keep then keep = rows[#rows]; live_widget = keep end
    local closed = 0
    for _, widget in ipairs(rows) do
        if widget ~= keep then
            widget._miu_superseded = true
            widget._miu_suppress_restore = true
            pcall(UIManager.close, UIManager, widget)
            closed = closed + 1
        end
    end
    if closed > 0 then logger.warn("[MiuRead][Home] duplicate roots removed", tostring(closed)) end
    return closed
end
function HomeView.current() return live_widget end
function HomeView.is_shown()
    HomeView.prune_duplicates()
    return live_widget and not live_widget._miu_closed and UIManager:isWidgetShown(live_widget)
end
function HomeView.is_parked()
    return HomeView.is_shown() and live_widget._miu_input_suspended==true
end
-- Keep the rendered home in UIManager's stack while ReaderUI owns the screen.
-- This avoids briefly exposing FileManager during open/close, while disabling
-- all home input prevents the stale gesture-zone issue seen in older builds.
function HomeView.park()
    if not HomeView.is_shown() then return false end
    live_widget._miu_input_suspended=true
    live_widget._miu_resume_interaction_callback=nil
    live_widget._miu_resume_waiting_interaction=false
    if live_widget._section_clean_refresh_task then
        UIManager:unschedule(live_widget._section_clean_refresh_task)
        live_widget._section_clean_refresh_task=nil
    end
    Repaint.cancel("home.clean." .. tostring(live_widget))
    -- Reader keeps only the currently visible lightweight shell. Inactive
    -- rendered section layers (and their cover surfaces) are released here.
    if type(live_widget._clear_inactive_section_cache)=="function" then live_widget:_clear_inactive_section_cache() end
    logger.info("[MiuRead][HomeShell] parked light","active_section=",tostring(live_widget.opts and live_widget.opts.section_cache_key or ""))
    return true
end
function HomeView.suspend()
    if not HomeView.is_shown() then return false end
    live_widget._miu_device_suspended=true
    live_widget._dimension_refresh_generation=(tonumber(live_widget._dimension_refresh_generation) or 0)+1
    if live_widget._dimension_refresh_task then
        UIManager:unschedule(live_widget._dimension_refresh_task)
        live_widget._dimension_refresh_task=nil
    end
    live_widget:_capture_pending_dimensions()
    return true
end
function HomeView.unpark(skip_dirty,opts)
    if not HomeView.is_shown() then return false end
    opts=type(opts)=="table" and opts or {}
    live_widget._miu_device_suspended=false
    local rebuilt=live_widget:_commit_pending_dimensions(false)
    live_widget._miu_input_suspended=false
    if type(opts.on_interaction)=="function" then
        live_widget._miu_resume_interaction_callback=opts.on_interaction
        live_widget._miu_resume_waiting_interaction=true
        live_widget._miu_last_interaction_at=0
    end
    if live_widget._metrics_cache then live_widget:_register_top_swipe(live_widget._metrics_cache) end
    if skip_dirty~=true then UIManager:setDirty(live_widget,rebuilt and "full" or "ui")
    elseif rebuilt then UIManager:setDirty(live_widget,"full") end
    return true
end
-- FileManager is recreated after ReaderUI closes so KOReader's docless
-- plugins (including Gesture Manager) remain alive beneath MiuRead. Move the
-- already-built home above that native base without closing/rebuilding it.
function HomeView.raise(skip_dirty)
    HomeView.prune_duplicates()
    if not HomeView.is_shown() then return false end
    local stack = UIManager._window_stack or {}
    local window, index
    for i = #stack, 1, -1 do
        if stack[i] and stack[i].widget == live_widget then
            window, index = stack[i], i
            break
        end
    end
    if not window then return false end
    table.remove(stack, index)
    local insert_at = 1
    -- Match UIManager:show ordering for a standard non-modal widget: below
    -- modal dialogs/toasts, above the uppermost normal page.
    for i = #stack, 0, -1 do
        local top = stack[i]
        if top and top.widget and top.widget.toast then
            -- Keep looking below the toast group.
        elseif not top or not top.widget or not top.widget.modal then
            insert_at = i + 1
            break
        end
    end
    table.insert(stack, insert_at, window)
    if skip_dirty~=true then UIManager:setDirty(live_widget, "ui") end
    return true
end
function HomeView.resume(opts)
    if not HomeView.is_shown() then return false end
    opts=opts or {}
    live_widget._miu_device_suspended=false
    local rebuilt=live_widget:_commit_pending_dimensions(opts.rebuild_visual==true)
    live_widget._miu_input_suspended=false
    live_widget._miu_resume_interaction_callback=opts.on_interaction
    live_widget._miu_resume_waiting_interaction=true
    live_widget._miu_last_interaction_at=0
    if live_widget._metrics_cache then live_widget:_register_top_swipe(live_widget._metrics_cache) end
    -- Resume never reorders UIManager._window_stack. If the long-sleep visual
    -- geometry is stale, rebuild this existing widget in place and repaint it.
    UIManager:setDirty(live_widget,rebuilt and "full" or "ui")
    return true
end

function HomeView.close(full_refresh)
    HomeView.prune_duplicates()
    if live_widget and not live_widget._miu_closed then UIManager:close(live_widget) end
    live_widget = nil
    if full_refresh == true then
        UIManager:scheduleIn(.04, function()
            if UIManager._exit_code == nil then UIManager:setDirty("all", "full") end
        end)
    end
end
function HomeView.refresh(kind)
    if not HomeView.is_shown() then return false end
    local ok, err = pcall(live_widget.update, live_widget, live_widget.opts or {}, kind or "content")
    if not ok then logger.warn("[MiuRead][Home] refresh failed", tostring(err)); return false end
    return true
end
function HomeView.update_header(fields)
    if not HomeView.is_shown() or not live_widget.updateHeader then return false end
    local ok, updated = pcall(live_widget.updateHeader, live_widget, fields or {})
    if not ok then logger.warn("[MiuRead][Home] header update failed", tostring(updated)); return false end
    return updated~=false
end
function HomeView.update_time(text)
    if not HomeView.is_shown() or not live_widget.updateDashboard then return false end
    local ok, updated = pcall(live_widget.updateDashboard, live_widget, {clock_text=tostring(text or "--:--")})
    if not ok then logger.warn("[MiuRead][Home] clock update failed", tostring(updated)); return false end
    return updated~=false
end
function HomeView.update_dashboard(fields)
    if not HomeView.is_shown() or not live_widget.updateDashboard then return false end
    local ok, updated = pcall(live_widget.updateDashboard, live_widget, fields or {})
    if not ok then logger.warn("[MiuRead][Home] dashboard update failed", tostring(updated)); return false end
    return updated~=false
end
function HomeView.update_section(opts)
    if not HomeView.is_shown() or not live_widget.updateSection then return false end
    local ok, err = pcall(live_widget.updateSection, live_widget, opts or {})
    if not ok then logger.warn("[MiuRead][Home] section update failed", tostring(err)); return false end
    return true
end
function HomeView.shelf_thumbnail_size(oversample)
    if HomeView.is_shown() and live_widget then
        local slots=type(live_widget._section_book_slots)=="table" and live_widget._section_book_slots or {}
        for _,slot in pairs(slots) do
            if slot and tonumber(slot.w) and tonumber(slot.h) then
                return shelf_cover_target_size(slot.w,slot.h,oversample)
            end
        end
    end
    -- Conservative 4-column fallback used before the first shelf slots exist.
    local sw,sh=Screen:getWidth(),Screen:getHeight()
    local card_w=math.max(1,math.floor(sw/4))
    local card_h=math.max(1,math.floor(sh*.30))
    return shelf_cover_target_size(card_w,card_h,oversample)
end

function HomeView.update_book(book_id)
    if not HomeView.is_shown() or not live_widget.updateBook then return false end
    local ok, updated = pcall(live_widget.updateBook, live_widget, book_id)
    if not ok then logger.warn("[MiuRead][Home] book update failed", tostring(updated)); return false end
    return updated==true
end
function HomeView.update_hero(hero)
    if not HomeView.is_shown() or not live_widget.updateHero then return false end
    local ok, updated = pcall(live_widget.updateHero, live_widget, hero)
    if not ok then logger.warn("[MiuRead][Home] hero update failed", tostring(updated)); return false end
    return updated~=false
end
function HomeView.show(opts, refresh_kind)
    opts = opts or {}
    HomeView.prune_duplicates()
    if HomeView.is_shown() then
        local ok, err = pcall(live_widget.update, live_widget, opts, refresh_kind)
        if ok then return live_widget end
        logger.warn("[MiuRead][Home] in-place update failed", tostring(err))
    end
    if live_widget and not live_widget._miu_closed then
        live_widget._miu_superseded = true
        live_widget._miu_suppress_restore = true
        UIManager:close(live_widget)
    end
    local ok, widget = pcall(HomeWidget.new, HomeWidget, {opts = opts})
    if not ok or not widget then
        logger.err("[MiuRead][Home] build failed", tostring(widget))
        return nil, tostring(widget)
    end
    home_generation = home_generation + 1
    widget._miu_home_generation = home_generation
    widget._miu_resume_interaction_callback=opts.on_interaction
    widget._miu_resume_waiting_interaction=false
    live_widget = widget
    UIManager:show(widget, "ui", widget.dimen)
    HomeView.prune_duplicates()
    return widget
end
return HomeView
