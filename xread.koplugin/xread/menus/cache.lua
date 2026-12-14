-- xread.koplugin/xread/menus/cache.lua

local Safe = require("xread.core.err").scope("cache")
local M, P = {}, require("xread.menus.prelude")
-- 0.6.248：轻提示走 MessageBox.toast，不再绕 XRead:toast
local MessageBox = require("xread.ui.message_box")
local ComicCache = require("xread.cache.comic_cache")
local Paths = require("xread.core.paths")
local Err = require("xread.core.err")
local Autotest, UIManager, Device, Screen = P.Autotest, P.UIManager, P.Device, P.Screen
local _, T, Repaint, MenuBuilder = P._, P.T, P.Repaint, P.MenuBuilder
function M.setup(env)
    local XRead =
        env.XRead

    function XRead:cacheDepthCount()
        local v = tostring(self:getSetting("cache_depth", "50") or "50")
        if v == "none" or v == "" then return nil end
        if v == "all" then return 0 end
        local n = tonumber(v)
        if not n or n < 1 then return 50 end
        return n
    end

    function XRead:cacheDepthLimit()
        local v = tostring(self:getSetting("cache_depth", "50") or "50")
        if v == "none" or v == "" then return 0 end
        if v == "all" then return math.huge end
        local n = tonumber(v)
        if not n or n < 1 then n = 50 end
        return n
    end

    function XRead:showCacheManage()
        local VerticalGroup, HorizontalGroup, HorizontalSpan, VerticalSpan,
            FrameContainer, CenterContainer, LeftContainer, RightContainer,
            InputContainer, TextWidget, TextBoxWidget, Button, LineWidget,
            GestureRange, Font, Blitbuffer, Geom, Modal = require("xread.ui.menu_panel").widgets()
        local _sw, sh, W, pad, inner_w, hpad, content_w, row_h = require("xread.ui.menu_panel").dims()
        -- 标签列比设置页略宽一点：「前端章节预缓存额度」比原来长两个字
        local label_w = math.floor(content_w * 0.54)
        local ctl_w = math.max(1, content_w - label_w)
        local face_title = Font:getFace("cfont", 22)
        local face_group = Font:getFace("cfont", 15)
        local face_row = Font:getFace("cfont", 17)
        local face_hint = Font:getFace("smallinfofont", 13)
        local seg_h = row_h - Screen:scaleBySize(14)
        local seg_gap = Screen:scaleBySize(8)
        local dialog  -- forward

        local function closeSelf()
            Repaint.close(dialog)
        end

        local function refreshDialog()
            if dialog then Repaint.close(dialog, "ui") end
            UIManager:setDirty("all", "ui")
            self:showCacheManage()
        end

        -- ---------- 版式零件（与设置页共用 menu_builder） ----------
        local MB = MenuBuilder.new{
            inner_w = inner_w, content_w = content_w, hpad = hpad, row_h = row_h,
            label_w = label_w, ctl_w = ctl_w,
            faces = { group = face_group, row = face_row, value = face_value },
            title = { color = Blitbuffer.COLOR_GRAY_5, gap_top = Screen:scaleBySize(14) },
        }
        local groupTitle = MB.group_title
        local card, ctlRow = MB.card, MB.ctl_row

        -- 0.6.230：分段按钮收到 xread.ui.setting_rows（与设置页/测试页同一份实现）
        local SettingRows = require("xread.ui.setting_rows")
        local SegButton = SettingRows.segButton(Font:getFace("cfont", 15))

        -- ---------- 前端缓存预加载章节（− n ＋） ----------
        local step_btn_w = Screen:scaleBySize(46)
        local value_w = Screen:scaleBySize(62)
        local value_widget
        local function bumpChapters(delta)
            local v = math.max(1, math.min(200, (tonumber(self:getSetting("max_chapters", "3")) or 3) + delta))
            self:saveSetting("max_chapters", tostring(v))
            if value_widget and value_widget.setText then
                Safe.safe(function()
                    value_widget:setText(tostring(v))
                    value_widget:getSize()
                end)
                UIManager:setDirty(dialog or "all", "ui")
            else
                refreshDialog()
            end
        end
        local function stepButton(text, delta)
            return Button:new{
                text = text, text_font_face = "cfont", text_font_size = 20,
                text_font_bold = true, bordersize = 1, radius = 6,
                width = step_btn_w, height = seg_h,
                callback = function() bumpChapters(delta) end,
            }
        end
        value_widget = TextWidget:new{
            text = tostring(tonumber(self:getSetting("max_chapters", "3")) or 3),
            face = face_row, bold = true, fgcolor = Blitbuffer.COLOR_BLACK,
        }
        local stepper = HorizontalGroup:new{ align = "center",
            stepButton("－", -1),
            CenterContainer:new{ dimen = Geom:new{ w = value_w, h = row_h }, value_widget },
            stepButton("＋", 1),
        }
        local stepper_row = ctlRow(_("前端缓存预加载章节"), stepper)

        -- ---------- 后端缓存预加载章节（50 章 / 100 章 / 全部） ----------
        local DEPTH_OPTIONS = {
            { key = "50", label = _("50 章") },
            { key = "100", label = _("100 章") },
            { key = "all", label = _("全部") },
        }
        local depth = tostring(self:getSetting("cache_depth", "50") or "50")
        if depth ~= "all" and depth ~= "100" and depth ~= "none" then depth = "50" end
        local seg_w = math.max(Screen:scaleBySize(56),
            math.floor((ctl_w - seg_gap * (#DEPTH_OPTIONS - 1)) / #DEPTH_OPTIONS))
        local depth_group = HorizontalGroup:new{ align = "center" }
        for _i, opt in ipairs(DEPTH_OPTIONS) do
            local key, active = opt.key, depth == opt.key
            depth_group[#depth_group + 1] = SegButton:new{
                text = opt.label, width = seg_w, height = seg_h, active = active,
                callback = function()
                    -- 再点一次同一个 = 取消（不缓存），与设置页原来的语义一致
                    self:saveSetting("cache_depth", active and "none" or key)
                    refreshDialog()
                end,
            }
            if _i < #DEPTH_OPTIONS then
                depth_group[#depth_group + 1] = HorizontalSpan:new{ width = seg_gap }
            end
        end
        local depth_row = ctlRow(_("后端缓存预加载章节"), depth_group)

        -- ---------- 实际总占用：取值 / 格式化 / 原地刷新（0.6.203） ----------
        -- 0.6.159 起这里把两套额度之外的真实占用摆出来（合计 + 明细）。
        -- 旧实现是一次性 IIFE：算完就把两个 TextWidget 埋进树里、外面不留引用，
        -- 于是「清除」按钮没有任何指针能更新它们 —— 用户清了缓存，数字还是老的
        -- （截图 2：共 46.0 MB 一动不动）。
        -- 现在取值、格式化各自成函数、数字控件提到外层：清除后只 setText + 局部重画，
        -- 不整面板重建（重建要关掉再弹一次，面板本来就高，还会闪一下）。
        local usage_total_tw, usage_detail_tw
        local XUtil = require("xread.core.util")
        local lfs = require("libs/libkoreader-lfs")
        local LocalUtil
        Safe.safe(function() LocalUtil = require("xread.core.local_util") end)

        local function cacheBaseDir()
            local root = self.chapter_cache and self.chapter_cache.root or ""
            return tostring(root):match("(.*)/chapters$")
        end

        -- 漫画判定：先看条目自带的显式标记/分类，再看落盘的 _.comic 标记。
        local function isComicEntry(book)
            if type(book) ~= "table" then return false end
            if book.isComic == true or book.is_comic == true then return true end
            local type_name = tostring(book.type or book.bookType or "")
            if type_name == "comic" or type_name == "manga" then return true end
            local kind = tostring(book.kind or "")
            if kind:find("漫画", 1, true) then return true end
            if kind:lower():find("comic", 1, true) then return true end
            local url = tostring(book.bookUrl or "")
            if url:match("%.cbz$") or url:match("%.cbr$") then return true end
            if LocalUtil and LocalUtil.isComic then
                local ok, comic = Safe.safe(LocalUtil.isComic, book)
                if ok and comic then return true end
            end
            return false
        end

        -- 缓存目录里的封面按 <djb2(bookUrl)>-<md5>.png 命名；
        -- 目录元数据按 chapters_<hash64(bookUrl)>.json 命名。
        -- 把当前书架里的书做成「指纹 -> 小说/漫画」映射，才能把这两块占用拆开。
        local function bookTypeMaps()
            local cover_map, meta_map = {}, {}
            local books = self._shelf_books
            if (not books or #books == 0) and self.meta_cache then
                local ok, cached = Safe.safe(function() return self.meta_cache:getShelf(nil) end)
                if ok and type(cached) == "table" then books = cached end
            end
            for _i, b in ipairs(books or {}) do
                local url = tostring(b.bookUrl or "")
                if url ~= "" then
                    local kind = isComicEntry(b) and "comic" or "novel"
                    cover_map[XUtil.hash(url)] = kind
                    meta_map[XUtil.hash64(url)] = kind
                end
            end
            return cover_map, meta_map
        end

        local function eachFile(dir, fn)
            if not dir then return end
            local ok, iter, obj = Safe.probe(lfs.dir, dir)
            if not ok then return end
            for name in iter, obj do
                if type(name) == "string" and name:sub(1, 1) ~= "." then
                    local path = dir .. "/" .. name
                    local attr = lfs.attributes(path)
                    if attr and attr.mode == "file" then
                        fn(name, path, tonumber(attr.size) or 0)
                    end
                end
            end
        end

        local function dirBytesByType(dir, key_fn)
            local out = { novel = 0, comic = 0 }
            eachFile(dir, function(name, _path, size)
                local kind = key_fn(name)
                if kind then out[kind] = out[kind] + size end
            end)
            return out
        end

        -- 只删除能明确归到当前书架某本书的文件；shelf.json / 未知孤儿一律不碰。
        local function usageNumbers()
            local text_b, comic_b = 0, 0
            local novel_cover_b, novel_meta_b, comic_cover_b, comic_meta_b = 0, 0, 0, 0
            Safe.safe(function()
                local st = self.chapter_cache and self.chapter_cache:stats()
                text_b = (st and tonumber(st.bytes)) or 0
            end)
            Safe.safe(function()
                local base = cacheBaseDir()
                if not base then return end
                local ComicCache = require("xread.cache.comic_cache")
                local st = ComicCache.stats(base)
                comic_b = (st and tonumber(st.bytes)) or 0
                local cover_map, meta_map = bookTypeMaps()
                local function coverKind(name)
                    local fp = name:match("^(%x+)%-")
                    return fp and cover_map[fp] or nil
                end
                local function metaKind(name)
                    local fp = name:match("chapters_(%x+)")
                    return fp and meta_map[fp] or nil
                end
                local cov = dirBytesByType(base .. "/covers", coverKind)
                local met = dirBytesByType(base .. "/meta", metaKind)
                novel_cover_b, comic_cover_b = cov.novel, cov.comic
                novel_meta_b, comic_meta_b = met.novel, met.comic
            end)
            return text_b, comic_b, novel_cover_b, novel_meta_b, comic_cover_b, comic_meta_b
        end
        local function mbText(n)
            return string.format("%.1f MB", (tonumber(n) or 0) / 1048576)
        end
        -- 0.6.229：额度不再集中成一个「额度」区，而是跟随小说 / 漫画各自展示。
        -- 小说占用 = 章节 + 封面 + 目录（这些都属于书籍侧缓存）；漫画占用 = 漫画缓存。
        local function novelUsageTexts()
            local text_b, _comic_b, cover_b, meta_b = usageNumbers()
            return T(_("共 %1"), mbText(text_b + cover_b + meta_b)),
                T(_("章节 %1 · 封面 %2 · 目录 %3"),
                    mbText(text_b), mbText(cover_b), mbText(meta_b))
        end
        local function comicUsageTexts()
            local _text_b, comic_b, _nc, _nm, cover_b, meta_b = usageNumbers()
            return T(_("共 %1"), mbText(comic_b + cover_b + meta_b)),
                T(_("漫画 %1 · 封面 %2 · 目录 %3"),
                    mbText(comic_b), mbText(cover_b), mbText(meta_b))
        end
        local usage_updaters = {}
        local function refreshUsage()
            for _i, fn in ipairs(usage_updaters) do Safe.safe(fn) end
            -- 只刷本面板：Modal 的 alpha 会让下层一起重画，遮罩只叠一次（见 modal.lua 0.6.203）
            if dialog then
                UIManager:setDirty(dialog, "ui")
            else
                UIManager:setDirty("all", "ui")
            end
        end
        local function usageBlock(texts_fn)
            local total_s, detail_s = texts_fn()
            local label_tw = TextWidget:new{
                text = _("实际占用"), face = face_row, bold = true,
                fgcolor = Blitbuffer.COLOR_BLACK,
            }
            local total_tw = TextWidget:new{
                text = total_s, face = face_row, bold = true,
                fgcolor = Blitbuffer.COLOR_BLACK,
            }
            local detail_tw = TextWidget:new{
                text = detail_s, face = face_hint, max_width = content_w,
                fgcolor = Blitbuffer.COLOR_GRAY_5,
            }
            local ok_ls, ls = Safe.safe(function() return label_tw:getSize() end)
            local ok_ts, ts = Safe.safe(function() return total_tw:getSize() end)
            local filler_w = content_w - ((ok_ls and ls.w) or 0) - ((ok_ts and ts.w) or 0)
            if filler_w < 0 then filler_w = 0 end
            local head = HorizontalGroup:new{ align = "center",
                HorizontalSpan:new{ width = hpad },
                label_tw,
                HorizontalSpan:new{ width = filler_w },
                total_tw,
                HorizontalSpan:new{ width = hpad },
            }
            local detail = HorizontalGroup:new{ align = "top",
                HorizontalSpan:new{ width = hpad },
                VerticalGroup:new{ align = "left",
                    detail_tw,
                    VerticalSpan:new{ width = Screen:scaleBySize(8) },
                },
                HorizontalSpan:new{ width = hpad },
            }
            usage_updaters[#usage_updaters + 1] = function()
                local total_s2, detail_s2 = texts_fn()
                if total_tw.text ~= total_s2 then
                    Safe.safe(function() total_tw:setText(total_s2) end)
                end
                if detail_tw.text ~= detail_s2 then
                    Safe.safe(function() detail_tw:setText(detail_s2) end)
                end
            end
            return VerticalGroup:new{ align = "left", head, detail }, total_tw, detail_tw
        end
        -- ---------- 两个额度行：章节 32/64/128M，漫画 64/128/256M，各带「清除」 ----------
        -- 0.6.166（Batch3）：补 32M 档给 KPW3 这类 500MB 内存设备；
        -- 低内存机型首次使用时默认选 32M，避免章节 + 漫画各 64M 挤压原生页缓存。
        local default_quota_mb = 64
        -- 0.6.265（问题归档 #12）：KOReader 的 Device 没有 hasFeature 方法，
        -- 原来这一行每次进缓存页都记一条 "hasFeature (a nil value)"，且低内存
        -- 机型永远拿不到 32M 档。改成直接读 /proc/meminfo 的 MemTotal。
        Safe.safe(function()
            local total_kb = nil
            local f = io.open("/proc/meminfo", "r")
            if f then
                local head = f:read("*l") or ""
                f:close()
                total_kb = tonumber(head:match("MemTotal:%s*(%d+)"))
            end
            -- ≤768MB 视为低内存机型（KPW3 是 512MB，Kindle 基础款 256/512MB）
            if total_kb and total_kb > 0 and total_kb <= 786432 then
                default_quota_mb = 32
            end
        end)
        local quota_w = math.max(Screen:scaleBySize(52),
            math.floor((ctl_w - seg_gap * 3) / 4))
        local function quotaRow(label_text, setting_key, default_mb, clear_fn, clear_label, options)
            local now = tonumber(self:getSetting(setting_key, default_mb)) or default_mb
            local group = HorizontalGroup:new{ align = "center" }
            for _i, mb in ipairs(options or { 32, 64, 128 }) do
                local mb_v = mb
                group[#group + 1] = SegButton:new{
                    text = T(_("%1M"), tostring(mb_v)),
                    width = quota_w, height = seg_h,
                    active = (now == mb_v),
                    callback = function()
                        self:saveSetting(setting_key, mb_v)
                        refreshDialog()
                    end,
                }
                group[#group + 1] = HorizontalSpan:new{ width = seg_gap }
            end
            local clear_btn = SegButton:new{
                text = _("清除"), width = quota_w, height = seg_h, active = false,
                callback = function()
                    local freed = 0
                    Safe.safe(function() freed = clear_fn() end)
                    -- 0.6.203：清完必须立刻重算「实际总占用」那一块。
                    -- 原来只弹 toast，数字停在被清之前的值（用户点了清除，46.0 MB 纹丝不动）。
                    refreshUsage()
                    MessageBox.toast(T(_("已清除%1：%2"), clear_label,
                        string.format("%.1f MB", (tonumber(freed) or 0) / 1048576)), 3)
                end,
            }
            group[#group + 1] = clear_btn
            -- 第二个返回值是「清除」按钮本体：验收用例要走用户真实路径（点按钮），
            -- 而不是绕过 UI 直接调 clear_fn（那样测不到刷新逻辑）。
            return ctlRow(label_text, group), clear_btn
        end
        local function clearChapterCache()
            if self.chapter_cache and self.chapter_cache.clearAll then
                return self.chapter_cache:clearAll()
            end
            return 0
        end
        local function clearComicCache()
            -- 0.6.253：直接清漫画包，走 Err.safe（失败留 E<模块><序号>，不占 pcall 额度）
            local ok, freed = Err.safe("cache", "cache.clear_comic", nil,
                ComicCache.clearAll, Paths.bookDir())
            if not ok then return 0 end
            return tonumber(freed) or 0
        end
        local quota_row, clear_chapter_btn = quotaRow(_("前端章节预缓存额度"), "chapter_cache_mb",
            default_quota_mb, clearChapterCache, _("章节缓存"))
        -- 0.6.235：漫画包比章节大得多，档位单独一套（64/128/256M），默认 128M
        local comic_row = quotaRow(_("前端漫画预缓存额度"), "comic_cache_mb", 128,
            clearComicCache, _("漫画缓存"), { 64, 128, 256 })

        local novel_usage, usage_total_tw, usage_detail_tw = usageBlock(novelUsageTexts)
        local comic_usage = usageBlock(comicUsageTexts)

        -- 验收钩子（XREAD_AUTOTEST）：只读「屏上数字 / 重新扫盘的数字」与两个清除入口，
        -- 供 TC-36 核对「清除后必须刷新」。生产环境（非 autotest）不建这个表。
        if Autotest.enabled() then
            self._cache_ui = {
                usage_total = function() return usage_total_tw and usage_total_tw.text end,
                usage_detail = function() return usage_detail_tw and usage_detail_tw.text end,
                usage_now = novelUsageTexts,
                clear_chapter = clearChapterCache,
                clear_comic = clearComicCache,
                refresh_usage = refreshUsage,
                -- 走用户真实路径：按「清除」按钮（回调里 refreshUsage + toast）
                press_clear_chapter = function()
                    Safe.safe(function() clear_chapter_btn:onTap() end)
                end,
            }
        end

        -- ---------- 0.6.151（D15）：漫画三个「只在 settings 里、没有入口」的开关 ----------
        -- comic_chapters / comic_open_budget / comic_pages_limit 以前只能改配置文件，
        -- 真机上用户没法调「预取几话 / 首话等多久 / 首屏先下几页」，出问题只能猜。
        local function mkStepBtn(text, cb)
            return Button:new{
                text = text, text_font_face = "cfont", text_font_size = 20,
                text_font_bold = true, bordersize = 1, radius = 6,
                width = step_btn_w, height = seg_h,
                callback = cb,
            }
        end
        local function stepperRow(label_text, key, default_v, min_v, max_v, suffix)
            local cur = tonumber(self:getSetting(key, tostring(default_v))) or default_v
            if cur < min_v then cur = min_v elseif cur > max_v then cur = max_v end
            local w_widget
            local function setVal(v)
                v = math.max(min_v, math.min(max_v, v))
                self:saveSetting(key, tostring(v))
                if w_widget and w_widget.setText then
                    Safe.safe(function()
                        w_widget:setText(tostring(v) .. (suffix or ""))
                        w_widget:getSize()
                    end)
                    UIManager:setDirty(dialog or "all", "ui")
                else
                    refreshDialog()
                end
            end
            local function curVal()
                return math.max(min_v, math.min(max_v,
                    tonumber(self:getSetting(key, tostring(default_v))) or default_v))
            end
            w_widget = TextWidget:new{
                text = tostring(cur) .. (suffix or ""), face = face_row, bold = true,
                fgcolor = Blitbuffer.COLOR_BLACK,
            }
            return ctlRow(label_text, HorizontalGroup:new{ align = "center",
                mkStepBtn("－", function() setVal(curVal() - 1) end),
                CenterContainer:new{ dimen = Geom:new{ w = value_w, h = row_h }, w_widget },
                mkStepBtn("＋", function() setVal(curVal() + 1) end),
            })
        end
        local function segRow(label_text, key, default_key, options)
            local cur = tostring(self:getSetting(key, default_key) or default_key)
            local w = math.max(Screen:scaleBySize(56),
                math.floor((ctl_w - seg_gap * (#options - 1)) / #options))
            local group = HorizontalGroup:new{ align = "center" }
            for i, opt in ipairs(options) do
                local k = opt.key
                group[#group + 1] = SegButton:new{
                    text = opt.label, width = w, height = seg_h, active = (cur == k),
                    callback = function()
                        self:saveSetting(key, k)
                        refreshDialog()
                    end,
                }
                if i < #options then
                    group[#group + 1] = HorizontalSpan:new{ width = seg_gap }
                end
            end
            return ctlRow(label_text, group)
        end
        -- 0.6.153：漫画区文案按用户口径改名（「预取几话」→「前端缓存预加载话数」等）
        local pref_row = stepperRow(_("前端缓存预加载话数"), "comic_chapters", 2, 1, 5, "")
        local budget_row = segRow(_("首屏预缓存最长时间"), "comic_open_budget", "30", {
            { key = "15", label = _("15 秒") },
            { key = "30", label = _("30 秒") },
            { key = "60", label = _("60 秒") },
        })
        local pages_row = segRow(_("首屏预缓存最大页数"), "comic_pages_limit", "20", {
            { key = "0", label = _("整话") },
            { key = "10", label = _("10 页") },
            { key = "20", label = _("20 页") },
        })
        -- chapter_cache_ttl 只管「目录 JSON 的新鲜度」，跟章节正文缓存无关。
        -- 名字容易让人以为能控制分片，这里单独成组并写明「前端目录缓存有效期」。
        -- 0.6.159（D25）：键名 chapter_cache_ttl 更名为 catalog_ttl（旧键由 getSetting 惰性迁移）。
        local ttl_row = segRow(_("前端目录缓存有效期"), "catalog_ttl", "1800", {
            { key = "600", label = _("10 分钟") },
            { key = "1800", label = _("30 分钟") },
            { key = "3600", label = _("1 小时") },
        })

        -- ---------- 组装（0.6.229：小说 / 漫画 / 目录） ----------
        -- 额度跟随各自分区：小说区放章节额度 + 小说实际占用，
        -- 漫画区放漫画额度 + 漫画实际占用；不再单独保留「额度」区。
        local rows = VerticalGroup:new{ align = "left" }
        rows[#rows + 1] = groupTitle(_("小说"))
        rows[#rows + 1] = card({ stepper_row, quota_row, novel_usage })
        rows[#rows + 1] = groupTitle(_("漫画"))
        rows[#rows + 1] = card({ pref_row, budget_row, pages_row, comic_row, comic_usage })
        rows[#rows + 1] = groupTitle(_("目录"))
        rows[#rows + 1] = card({ ttl_row, depth_row })
        rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(12) }
        -- 0.6.185：底部说明只留最要紧的一句（最多两行），细节都写在设置页的
        -- 「首屏预缓存最长时间 / 前端目录缓存有效期」行说明里，不再堆在面板底部。
        rows[#rows + 1] = TextBoxWidget:new{
            text = _("改完立即生效并保存。额度按「最近使用」回收，只删旧缓存，不动章节进度。"),
            face = face_hint, fgcolor = Blitbuffer.COLOR_GRAY_6,
            width = inner_w, alignment = "left",
        }

        -- 点空白 / 返回键关闭：所有改动已经即时保存，这里不需要再 saveDraft
        dialog = MB.card_panel{
            title = _("缓存管理"), rows = rows,
            inner_w = inner_w, pad = pad, sh = sh, W = W,
            face_title = face_title, edge = true,
            gap_top = pad,
            gap_bottom = 0,
            on_close = closeSelf,
        }
    end

end

return M
