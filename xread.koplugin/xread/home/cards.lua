local Autotest = require("xread.core.autotest"); local Blitbuffer = require("ffi/blitbuffer"); local _ = require("gettext"); local T = require("ffi/util").template
local CenterContainer = require("ui/widget/container/centercontainer"); local Geom = require("ui/geometry"); local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan"); local LeftContainer = require("ui/widget/container/leftcontainer"); local LineWidget = require("ui/widget/linewidget")
local OverlapGroup = require("ui/widget/overlapgroup"); local TextBoxWidget = require("ui/widget/textboxwidget"); local TextWidget = require("ui/widget/textwidget")
local VerticalGroup = require("ui/widget/verticalgroup"); local VerticalSpan = require("ui/widget/verticalspan"); local Widget = require("ui/widget/widget")
local U = require("xread.uikit.util"); local UiScale = require("xread.uikit.ui_scale")
local Tokens = require("xread.uikit.tokens"); local Ui = require("xread.uikit.ui_components"); local Prims = require("xread.uikit.ui_primitives"); local Err = require("xread.core.err")
-- 0.6.282：首页卡片构建器（从 miui/home_view.lua 原样搬出，行为不变）。
-- 只做「给定数据 + 尺寸 -> widget」，不碰 HomeWidget 的实例状态。
-- 0.6.256：本文件不再用裸 pcall，统一走 guard（Err.safe 的薄封装，语义与 pcall 一致：
-- 成功原样透传返回值，失败返回 false, err_id 并写一行 [ERR]）
local guard = Err.scope("home_view", "home_view.guard").safe
-- 0.8.55：原 uikit/shelf_progress.lua 仅此处单消费者，内联以收口静态依赖边。
local function is_finished_book(row)
    if type(row) ~= "table" then return false end
    if row.finished_pending ~= nil then return row.finished_pending == true end
    if row.cloud_finished ~= nil then return row.cloud_finished == true end
    local n = tonumber(row.progress)
    if n and (n ~= n or n == math.huge or n == -math.huge) then n = nil end
    return row.finished == true or row.resolved_finished == true or (n or 0) >= 100
end
-- 与目录页 toc-kit 一致的 E-Ink 灰度语义：只写白天源色，夜间靠系统整屏反色。
-- 三态靠「明度 + 结构指示 + 字重」区分，不用色块/动画。
-- 注：0xCC 在 KOReader 是 COLOR_LIGHT_GRAY（不存在 COLOR_GRAY_C）；0x44 为 COLOR_GRAY_4。
local INK = {
    current   = Blitbuffer.COLOR_GRAY_4,      -- 当前/填充：深灰，避开纯黑拖影
    on_current= Blitbuffer.COLOR_WHITE,       -- 当前项上的字/指示条
    loading   = Blitbuffer.COLOR_LIGHT_GRAY,  -- 加载/轨道：中灰 #CCC
    on_loading= Blitbuffer.COLOR_BLACK,      -- 加载项文字：高对比
    muted     = Blitbuffer.COLOR_BLACK,       -- 辅助信息：真机灰字偏浅，统一纯黑
    border    = Blitbuffer.COLOR_GRAY_D,      -- 常规边框
    border_strong = Blitbuffer.COLOR_GRAY_6,  -- 强边框/分隔线
    gap       = Blitbuffer.COLOR_GRAY_E,      -- 间隙
}
local OffsetContainer = Prims.OffsetContainer
local fixed_frame = Prims.frame
local function background(width, height)
    return fixed_frame(width, height, {background = Blitbuffer.COLOR_WHITE})
end
-- 卡片统一 0.2s 防抖：首页卡片是「点一下开书」，误触代价太大
local function tappable(width, height, child, callback, hold_callback)
    return Prims.tappable(width, height, child, callback, hold_callback, {debounce = .20})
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
            face = Tokens.tf("list.meta"), fgcolor = Blitbuffer.COLOR_GRAY_6,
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
-- 文件夹/书籍卡片/封面目标尺寸共用同一套格子几何，避免三处公式漂移。
local function shelf_card_metrics(width, height, extra_h, extra_gaps)
    local pad = math.max(UiScale.dp(1, 0, 2), math.floor(width * .004))
    local inner_w = math.max(1, width - pad * 2)
    local title_h = math.max(UiScale.dp(29, 25, 40), math.min(UiScale.dp(39, 32, 47), math.floor(height * .155)))
    local vgap = UiScale.dp(2, 2, 4)
    local cover_h = math.max(UiScale.dp(78, 64, 108),
        height - title_h - (tonumber(extra_h) or 0) - vgap * (1 + (tonumber(extra_gaps) or 0)))
    local cover_w = math.max(UiScale.dp(54, 46, 78),
        math.min(math.floor(inner_w * .995), math.floor(cover_h * .715)))
    return pad, inner_w, title_h, vgap, cover_w, cover_h
end
local function shelf_folder_card(folder, width, height, callback)
    -- A folder occupies exactly one normal book slot.  Its visual body uses the
    -- same cover geometry as a book, so mixed folders/books stay on one grid.
    local _, inner_w, title_h, vgap, cover_w, cover_h = shelf_card_metrics(width, height)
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
        Ui.text(tostring(folder.title or "文件夹"), inner_w, title_h, Tokens.tf("card.folder_title"), {
            bold = true, alignment = "center", halign = "center",
        }),
    }
    return tappable(width, height, CenterContainer:new{dimen = Geom:new{w = width, h = height}, body}, function(anchor)
        if callback then callback(folder, anchor) end
    end)
end
local BADGE_OFFSETS = {
    {-1, 0}, {1, 0}, {0, -1}, {0, 1},
    {-1, -1}, {-1, 1}, {1, -1}, {1, 1},
}
local BadgeOutline = Widget:extend{
    width = 1, height = 1, text = "", face = nil,
}
function BadgeOutline:init()
    self.dimen = Geom:new{w = math.max(1, self.width), h = math.max(1, self.height)}
    self._radius = math.max(2, UiScale.dp(2, 2, 3))
    self._white = TextWidget:new{text = self.text, face = self.face, bold = true, fgcolor = Blitbuffer.COLOR_WHITE}
    self._black = TextWidget:new{text = self.text, face = self.face, bold = true, fgcolor = Blitbuffer.COLOR_BLACK}
end
function BadgeOutline:getSize()
    return self.dimen
end
function BadgeOutline:paintTo(bb, x, y)
    local size = self._black:getSize()
    local tx = math.floor((self.dimen.w - size.w) / 2)
    local ty = math.floor((self.dimen.h - size.h) / 2)
    for i = 1, #BADGE_OFFSETS do
        local off = BADGE_OFFSETS[i]
        self._white:paintTo(bb, x + tx + off[1] * self._radius, y + ty + off[2] * self._radius)
    end
    self._black:paintTo(bb, x + tx, y + ty)
end
function BadgeOutline:free()
    if self._white and self._white.free then guard(self._white.free, self._white) end
    if self._black and self._black.free then guard(self._black.free, self._black) end
end
-- 描边徽标只创建 2 个 TextWidget（旧实现 9 个），排版一次、绘制时偏移描边。
local function outlined_badge_text(text, width, height, badge_face)
    return BadgeOutline:new{text = text, width = width, height = height, face = badge_face}
end
local function shelf_cover_target_size(width, height, oversample)
    width = math.max(1, tonumber(width) or 1)
    height = math.max(1, tonumber(height) or 1)
    local _, _, _, _, cover_w, cover_h = shelf_card_metrics(width, height)
    local scale = math.max(1.0, math.min(1.25, tonumber(oversample) or 1.12))
    return math.max(1, math.floor(cover_w * scale + .5)), math.max(1, math.floor(cover_h * scale + .5))
end
local function shelf_book_card(book, width, height, callback, hold_callback, show_cover)
    if book and (book.local_folder==true or book.kind=="folder") then
        return shelf_folder_card(book,width,height,callback)
    end
    local progress_known = book.progress_known~=false and tonumber(book.progress)~=nil
    local progress = progress_known and math.max(0, math.min(100, tonumber(book.progress))) or 0
    local status = U.trim(tostring(book.status_text or ""))
    local downloaded = status == "已生成" or status == "已下载" or book.generated == true
        or book.downloaded == true or tostring(book.shelf_section or "") == "generated"
        or (book.file and tostring(book.file) ~= "" and U.file_exists(tostring(book.file)))
    local reading_badge = ""
    if is_finished_book(book) then reading_badge = "已读完"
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
    local status_h = status ~= "" and UiScale.dp(18, 15, 25) or 0
    local download_h = download_active and UiScale.dp(4, 3, 6) or 0
    local extra_gaps = (status_h > 0 and 1 or 0) + (download_h > 0 and 1 or 0)
    local _, inner_w, title_h, vgap, cover_w, cover_h = shelf_card_metrics(
        width, height, status_h + download_h, extra_gaps)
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
        body[#body + 1] = Ui.text(status, inner_w, status_h, Tokens.tf("card.badge"), {
            bold = true, alignment = "center", halign = "center", fgcolor = Blitbuffer.COLOR_BLACK,
        })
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
        fgcolor = Blitbuffer.COLOR_BLACK,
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
                fgcolor = Blitbuffer.COLOR_BLACK,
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
        }, Ui.text(label, math.max(1, visual_w - UiScale.dp(8, 6, 12)), visual_h,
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
    local ok_empty, Empty = guard(require, "xread.uikit.empty_state")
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
local CardsHero = require("xread.home.cards_hero").setup{
    Autotest = Autotest, U = U, UiScale = UiScale, Tokens = Tokens, Ui = Ui, guard = guard, INK = INK, OffsetContainer = OffsetContainer,
    fixed_frame = fixed_frame, background = background, tappable = tappable, image_widget = image_widget, placeholder = placeholder, }
return {
    OffsetContainer = OffsetContainer,
    guard = guard,
    intro_of = CardsHero.intro_of,
    background = background,
    tappable = tappable,
    image_widget = image_widget,
    placeholder = placeholder,
    solid_bar = solid_bar,
    progress_bar = progress_bar,
    section_header = section_header,
    notice_strip = notice_strip,
    home_card_outer_inset = CardsHero.home_card_outer_inset,
    hero_card = CardsHero.hero_card,
    hero_card_classic = CardsHero.hero_card_classic,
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
