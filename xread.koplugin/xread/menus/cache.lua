local Safe = require("xread.core.err").scope("cache")
local M, P = {}, require("xread.menus.prelude")
local MessageBox = require("xread.panels.message_box")
local ComicCache = require("xread.cache.comic_cache")
local Timer = package.loaded["xread.core.timer"] or require("xread.core." .. "timer")
local ProgressToast = package.loaded["xread.panels.progress_toast"] or require("xread.panels." .. "progress_toast")
local Paths = require("xread.core.paths")
local Err = require("xread.core.err")
local Poll = package.loaded["xread.core.poll"] or require("xread.core." .. "poll")
local Autotest, UIManager, Device, Screen = P.Autotest, P.UIManager, P.Device, P.Screen
local _, T, Repaint, MenuBuilder = P._, P.T, P.Repaint, P.MenuBuilder
function M.setup(env)
    local XRead =
        env.XRead
    local SHARED, api = env.SHARED, {}; local entries = SHARED.services.menu_entries or {}; SHARED.services.menu_entries = entries
    SHARED.services.cache_admin = api
    function api.cacheDepthCount(self)
        local v = tostring(SHARED.services.settings_log.getSetting(self, "cache_depth", "50") or "50")
        if v == "none" or v == "" then return nil end
        if v == "all" then return 0 end
        local n = tonumber(v)
        if not n or n < 1 then return 50 end
        return n
    end
    function api.cacheDepthLimit(self)
        local v = tostring(SHARED.services.settings_log.getSetting(self, "cache_depth", "50") or "50")
        if v == "none" or v == "" then return 0 end
        if v == "all" then return math.huge end
        local n = tonumber(v)
        if not n or n < 1 then n = 50 end
        return n
    end
    function entries.showCacheManage(self)
        local VerticalGroup, HorizontalGroup, HorizontalSpan, VerticalSpan,
            FrameContainer, CenterContainer, LeftContainer, RightContainer,
            InputContainer, TextWidget, TextBoxWidget, Button, LineWidget,
            GestureRange, Font, Blitbuffer, Geom, Modal = require("xread.panels.menu_panel").widgets()
        local _sw, sh, W, pad, inner_w, hpad, content_w, row_h = require("xread.panels.menu_panel").dims()
        local label_w = math.floor(content_w * 0.54)
        local ctl_w = math.max(1, content_w - label_w)
        local face_title = Font:getFace("cfont", 24)
        local face_group = Font:getFace("cfont", 17)
        local face_row = Font:getFace("cfont", 19)
        local face_hint = Font:getFace("smallinfofont", 14)
        local seg_h = row_h - Screen:scaleBySize(14)
        local seg_gap = Screen:scaleBySize(8)
        local dialog  -- forward
        local panel_closed = false
        local function closeSelf()
            if panel_closed then return end
            panel_closed = true
            local d = dialog
            if d then Repaint.close(d) end
        end
        local function refreshDialog(region)
            if panel_closed then return end
            if dialog then
                Repaint.setDirty(dialog, Repaint.panel_mode(), region or dialog._xread_panel_rect)
            else
                Repaint.setDirty("all", Repaint.panel_mode())
                entries.showCacheManage(self)
            end
        end
        local MB = MenuBuilder.new{
            inner_w = inner_w, content_w = content_w, hpad = hpad, row_h = row_h,
            label_w = label_w, ctl_w = ctl_w,
            faces = { group = face_group, row = face_row, value = face_row },
            title = { color = Blitbuffer.COLOR_BLACK, gap_top = Screen:scaleBySize(14) },
        }
        local groupTitle = MB.group_title
        local card, ctlRow = MB.card, MB.ctl_row
        local SettingRows = require("xread.panels.setting_rows")
        local SegButton = SettingRows.segButton(Font:getFace("cfont", 17))
        local step_btn_w = Screen:scaleBySize(46)
        local value_w = Screen:scaleBySize(62)
        local value_widget
        local stepper_row
        local function bumpChapters(delta)
            local v = math.max(1, math.min(200, (tonumber(SHARED.services.settings_log.getSetting(self, "max_chapters", "3")) or 3) + delta))
            SHARED.services.settings_log.saveSetting(self, "max_chapters", tostring(v))
            if value_widget and value_widget.setText then
                Safe.safe(function()
                    value_widget:setText(tostring(v))
                    value_widget:getSize()
                end)
                refreshDialog(Repaint.region_of(stepper_row and stepper_row[3]))
            else
                refreshDialog()
            end
        end
        local function stepButton(text, delta)
            return Button:new{
                text = text, text_font_face = "cfont", text_font_size = 22,
                text_font_bold = true, bordersize = 1, radius = 6,
                width = step_btn_w, height = seg_h,
                callback = function() bumpChapters(delta) end,
            }
        end
        value_widget = TextWidget:new{
            text = tostring(tonumber(SHARED.services.settings_log.getSetting(self, "max_chapters", "3")) or 3),
            face = face_row, bold = true, fgcolor = Blitbuffer.COLOR_BLACK,
        }
        local stepper = HorizontalGroup:new{ align = "center",
            stepButton("－", -1),
            CenterContainer:new{ dimen = Geom:new{ w = value_w, h = row_h }, value_widget },
            stepButton("＋", 1),
        }
        stepper_row = ctlRow(_("前端缓存预加载章节"), stepper)
        local DEPTH_OPTIONS = {
            { key = "50", label = _("50 章") },
            { key = "100", label = _("100 章") },
            { key = "all", label = _("全部") },
        }
        local depth = tostring(SHARED.services.settings_log.getSetting(self, "cache_depth", "50") or "50")
        if depth ~= "all" and depth ~= "100" and depth ~= "none" then depth = "50" end
        local seg_w = math.max(Screen:scaleBySize(56),
            math.floor((ctl_w - seg_gap * (#DEPTH_OPTIONS - 1)) / #DEPTH_OPTIONS))
        local depth_group = HorizontalGroup:new{ align = "center" }
        local depth_btns = {}
        local depth_row
        local function setDepthActive(active_key)
            for k, btn in pairs(depth_btns) do btn:setActive(k == active_key) end
        end
        for _i, opt in ipairs(DEPTH_OPTIONS) do
            local key, active = opt.key, depth == opt.key
            local btn
            btn = SegButton:new{
                text = opt.label, width = seg_w, height = seg_h, active = active,
                callback = function()
                    local next_depth = btn.active and "none" or key
                    SHARED.services.settings_log.saveSetting(self, "cache_depth", next_depth)
                    setDepthActive(next_depth ~= "none" and next_depth or nil)
                    refreshDialog(Repaint.region_of(depth_row and depth_row[3]))
                end,
            }
            depth_btns[key] = btn
            depth_group[#depth_group + 1] = btn
            if _i < #DEPTH_OPTIONS then
                depth_group[#depth_group + 1] = HorizontalSpan:new{ width = seg_gap }
            end
        end
        depth_row = ctlRow(_("后端缓存预加载章节"), depth_group)
        local usage_total_tw, usage_detail_tw
        local XUtil = require("xread.core.util")
        local lfs = require("libs/libkoreader-lfs")
        local LocalUtil
        Safe.safe(function() LocalUtil = require("xread.core.local_util") end)
        local function cacheBaseDir()
            local root = self.chapter_cache and self.chapter_cache.root or ""
            return tostring(root):match("(.*)/chapters$")
        end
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
        local function computeUsage()
            local text_b, comic_b, novel_cover_b, novel_meta_b, comic_cover_b, comic_meta_b = 0, 0, 0, 0, 0, 0
            Safe.safe(function()
                local st = self.chapter_cache and self.chapter_cache:stats()
                text_b = (st and tonumber(st.bytes)) or 0
            end)
            Safe.safe(function()
                local base = cacheBaseDir()
                if not base then return end
                local st = ComicCache.stats(base)
                comic_b = (st and tonumber(st.bytes)) or 0
                local cover_map, meta_map = bookTypeMaps()
                local function coverKind(name) local fp = name:match("^(%x+)%-") return fp and cover_map[fp] or nil end
                local function metaKind(name) local fp = name:match("chapters_(%x+)") return fp and meta_map[fp] or nil end
                local cov = dirBytesByType(base .. "/covers", coverKind)
                local met = dirBytesByType(base .. "/meta", metaKind)
                novel_cover_b, comic_cover_b = cov.novel, cov.comic
                novel_meta_b, comic_meta_b = met.novel, met.comic
            end)
            return { text_b = text_b, comic_b = comic_b, novel_cover_b = novel_cover_b,
                novel_meta_b = novel_meta_b, comic_cover_b = comic_cover_b, comic_meta_b = comic_meta_b }
        end
        local function mbText(n) return string.format("%.1f MB", (tonumber(n) or 0) / 1048576) end
        local function novelUsageTexts(snap)
            if not snap or snap.placeholder then return _("正在统计…"), _("读取缓存占用中") end
            local text_b, cover_b, meta_b = snap.text_b or 0, snap.novel_cover_b or 0, snap.novel_meta_b or 0
            return T(_("共 %1"), mbText(text_b + cover_b + meta_b)),
                T(_("章节 %1 · 封面 %2 · 目录 %3"), mbText(text_b), mbText(cover_b), mbText(meta_b))
        end
        local function comicUsageTexts(snap)
            if not snap or snap.placeholder then return _("正在统计…"), _("读取缓存占用中") end
            local comic_b, cover_b, meta_b = snap.comic_b or 0, snap.comic_cover_b or 0, snap.comic_meta_b or 0
            return T(_("共 %1"), mbText(comic_b + cover_b + meta_b)),
                T(_("漫画 %1 · 封面 %2 · 目录 %3"), mbText(comic_b), mbText(cover_b), mbText(meta_b))
        end
        local usage_snapshot = self._cache_usage_snapshot or { placeholder = true }
        local usage_updaters, usage_boxes = {}, {}
        local function refreshUsage()
            if panel_closed then return end
            for _i, fn in ipairs(usage_updaters) do Safe.safe(fn, usage_snapshot) end
            local panel_mode = Repaint.panel_mode()
            if dialog then
                Repaint.setDirty(dialog, panel_mode, Repaint.region_of(usage_boxes[1], usage_boxes[2]) or dialog._xread_panel_rect)
            else
                Repaint.setDirty("all", panel_mode)
            end
        end
        local function applyUsage(snap)
            if panel_closed then return end
            usage_snapshot = snap
            self._cache_usage_snapshot = snap
            refreshUsage()
        end
        local usage_seq = 0
        local function refreshUsageAsync()
            if panel_closed then return nil end
            usage_seq = usage_seq + 1
            local seq = usage_seq
            local function done(ok, data)
                if seq ~= usage_seq or panel_closed then return end
                if ok and type(data) == "table" then
                    applyUsage(data)
                else
                    -- 0.8.185：后台统计不可用/被禁用或失败时退回本地统计，避免“正在统计…”永久停留。
                    local ok_s, snap = Safe.safe(computeUsage)
                    if ok_s and type(snap) == "table" then applyUsage(snap) end
                end
            end
            local task, task_err = SHARED.services.backend.clientTask(self, "cache.stats",
                function() return computeUsage() end,
                done, { timeout = 20, rollout = "cache", scope = Timer.app_scope() })
            if not task and task_err ~= "unavailable" then done(false, nil) end
            return task
        end
        local function usageBlock(texts_fn)
            local total_s, detail_s = texts_fn(usage_snapshot)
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
                fgcolor = Blitbuffer.COLOR_BLACK,
            }
            local ok_ls, ls = Safe.safe(function() return label_tw:getSize() end)
            local ok_ts, ts = Safe.safe(function() return total_tw:getSize() end)
            local filler_w = content_w - ((ok_ls and ls.w) or 0) - ((ok_ts and ts.w) or 0)
            if filler_w < 0 then filler_w = 0 end
            local head = HorizontalGroup:new{ align = "center",
                HorizontalSpan:new{ width = hpad }, label_tw, HorizontalSpan:new{ width = filler_w },
                total_tw, HorizontalSpan:new{ width = hpad },
            }
            local detail = HorizontalGroup:new{ align = "top",
                HorizontalSpan:new{ width = hpad },
                VerticalGroup:new{ align = "left", detail_tw, VerticalSpan:new{ width = Screen:scaleBySize(8) } },
                HorizontalSpan:new{ width = hpad },
            }
            usage_updaters[#usage_updaters + 1] = function(snap)
                local total_s2, detail_s2 = texts_fn(snap)
                if total_tw.text ~= total_s2 then Safe.safe(function() total_tw:setText(total_s2) end) end
                if detail_tw.text ~= detail_s2 then Safe.safe(function() detail_tw:setText(detail_s2) end) end
            end
            local vg = VerticalGroup:new{ align = "left", head, detail }
            local box
            Safe.safe(function() box = LeftContainer:new{ dimen = Geom:new{ w = inner_w, h = math.max(1, vg:getSize().h) }, vg } end)
            if box then usage_boxes[#usage_boxes + 1] = box end
            return box or vg, total_tw, detail_tw
        end
        local default_quota_mb = 64
        Safe.safe(function()
            local total_kb = nil
            local f = io.open("/proc/meminfo", "r")
            if f then
                local head = f:read("*l") or ""
                f:close()
                total_kb = tonumber(head:match("MemTotal:%s*(%d+)"))
            end
            if total_kb and total_kb > 0 and total_kb <= 786432 then
                default_quota_mb = 32
            end
        end)
        local quota_w = math.max(Screen:scaleBySize(52),
            math.floor((ctl_w - seg_gap * 3) / 4))
        local runClear, requestClear, pending_clear_action
        local function triggerQuotaTrim(setting_key, mb_v)
            if setting_key == "chapter_cache_mb" then
                if not (self.chapter_cache and self.chapter_cache.gcSoon) then return end
                local ttl_days = tonumber(SHARED.services.settings_log.getSetting(self, "chapter_ttl_days", 30)) or 30
                self.chapter_cache:gcSoon(mb_v, nil, ttl_days > 0 and ttl_days * 86400 or 0)
                MessageBox.toast(_("额度已调低，后台回收超额缓存"), 2)
                Timer.fire("cache.quota_usage", 1.2, function() refreshUsageAsync() end, Timer.app_scope())
                return
            end
            local book = SHARED.session:get("book")
            local co = SHARED.services.comic_open
            if book and co and co.scheduleTrim then
                co.scheduleTrim(self, book, tonumber(SHARED.session:get("index")) or 1, true)
                MessageBox.toast(_("额度已调低，后台回收超额缓存"), 2)
                Timer.fire("cache.quota_usage", 1.2, function() refreshUsageAsync() end, Timer.app_scope())
            elseif SHARED.services.backend.clientTask then
                local function trim_fallback()
                    -- 0.8.185：后台回收被禁用/不可用或失败时退回当前线程回收，避免只提示不删缓存。
                    Safe.safe(function() return ComicCache.trimGlobal(Paths.bookDir(), mb_v, nil) end)
                    refreshUsageAsync()
                end
                local task, task_err = SHARED.services.backend.clientTask(self, "cache.trim", function()
                    local del, freed = ComicCache.trimGlobal(Paths.bookDir(), mb_v, nil)
                    return { del = del, freed = freed }
                end, function(ok)
                    if ok then refreshUsageAsync() else trim_fallback() end
                end, { timeout = 40, rollout = "cache", scope = Timer.app_scope() })
                if not task and task_err ~= "unavailable" then trim_fallback() end
                MessageBox.toast(_("额度已调低，后台回收超额缓存"), 2)
            end
        end
        local function quotaRow(label_text, setting_key, default_mb, clear_fn, clear_label, options)
            local now = tonumber(SHARED.services.settings_log.getSetting(self, setting_key, default_mb)) or default_mb
            local group = HorizontalGroup:new{ align = "center" }
            local opt_btns = {}
            local opt_row
            local function setQuotaActive(active_mb)
                for mb_k, btn in pairs(opt_btns) do btn:setActive(mb_k == active_mb) end
            end
            for _i, mb in ipairs(options or { 32, 64, 128 }) do
                local mb_v = mb
                local btn
                btn = SegButton:new{
                    text = T(_("%1M"), tostring(mb_v)),
                    width = quota_w, height = seg_h,
                    active = (now == mb_v),
                    callback = function()
                        local old = tonumber(SHARED.services.settings_log.getSetting(self, setting_key, default_mb)) or default_mb
                        SHARED.services.settings_log.saveSetting(self, setting_key, mb_v)
                        setQuotaActive(mb_v)
                        if mb_v < old then Safe.safe(function() triggerQuotaTrim(setting_key, mb_v) end) end
                        refreshDialog(Repaint.region_of(opt_row and opt_row[3]))
                    end,
                }
                opt_btns[mb_v] = btn
                group[#group + 1] = btn
                group[#group + 1] = HorizontalSpan:new{ width = seg_gap }
            end
            local clear_btn = SegButton:new{
                text = _("清除"), width = quota_w, height = seg_h, active = false,
                callback = function() requestClear(clear_fn, clear_label) end,
            }
            group[#group + 1] = clear_btn
            opt_row = ctlRow(label_text, group)
            return opt_row, clear_btn
        end
        local function clearChapterCache()
            if self.chapter_cache and self.chapter_cache.clearAll then
                return self.chapter_cache:clearAll()
            end
            return 0
        end
        local function clearComicCache()
            local ok, freed = Err.safe("cache", "cache.clear_comic", nil,
                ComicCache.clearAll, Paths.bookDir())
            if not ok then return 0 end
            return tonumber(freed) or 0
        end
        runClear = function(clear_fn, clear_label)
            local kind = (clear_label == _("漫画缓存")) and "comic" or "novel"
            Safe.safe(function()
                ProgressToast.show(T(_("正在清理%1…"), clear_label), { title = _("清理缓存"), activity = _("清理中"), buttons = true, only_cancel = true })
            end)
            local task, finished, cleanup_entry = nil, false, nil
            local scope, LC = Timer.app_scope(), SHARED.services.lifecycle
            local function detach_cleanup()
                if cleanup_entry and LC and type(LC.remove_cleanup) == "function" then Safe.safe(LC.remove_cleanup, cleanup_entry) end
                cleanup_entry = nil
            end
            local function finish(ok, freed, err)
                if finished then return end
                finished = true
                detach_cleanup()
                Safe.safe(function() ProgressToast.close() end)
                if not ok then
                    if err and err ~= "已取消" then MessageBox.toast(T(_("清理%1失败：%2"), clear_label, tostring(err)), 2.5) end
                    refreshUsageAsync()
                    return
                end
                freed = tonumber(freed) or 0
                local snap = usage_snapshot
                if snap and not snap.placeholder then
                    local copy = {}
                    for k, v in pairs(snap) do copy[k] = v end
                    if kind == "comic" then copy.comic_b = math.max(0, (copy.comic_b or 0) - freed)
                    else copy.text_b = math.max(0, (copy.text_b or 0) - freed) end
                    applyUsage(copy)
                end
                MessageBox.toast(T(_("已清除%1：%2"), clear_label,
                    string.format("%.1f MB", freed / 1048576)), 3)
                refreshUsageAsync()
            end
            if LC and scope and type(LC.add_cleanup) == "function" then
                cleanup_entry = LC.add_cleanup(scope, function()
                    cleanup_entry = nil
                    if finished then return end
                    finished = true
                    if task and type(task.cancel) == "function" then Safe.safe(task.cancel) end
                    Safe.safe(function() ProgressToast.close() end)
                end)
            end
            local new_task, task_err = SHARED.services.backend.clientTask(self, "cache.clear",
                function() return { freed = clear_fn() } end,
                function(ok, data, err) finish(ok, data and data.freed, err) end,
                { timeout = 60, rollout = "cache", scope = scope })
            task = new_task
            if not task then
                if task_err ~= "unavailable" then finish(false, 0, task_err or "无法启动后台任务") end
                return
            end
            Poll.every(0.15, function()
                if finished then return false end
                if ProgressToast.aborted() then
                    if task then task.cancel() end
                    finish(false, 0, "已取消")
                    return false
                end
                return true
            end, nil, scope)
        end
        requestClear = function(clear_fn, clear_label)
            pending_clear_action = function() runClear(clear_fn, clear_label) end
            MessageBox.confirm{
                title = _("确认清除"),
                msg = T(_("将删除全部%1缓存，且无法恢复，确定继续？"), clear_label),
                ok_text = _("清除"),
                cancel_text = _("取消"),
                callback = function(ok)
                    local act = pending_clear_action
                    pending_clear_action = nil
                    if ok and act then Safe.safe(act) end
                end,
            }
        end
        local quota_row, clear_chapter_btn = quotaRow(_("前端章节预缓存额度"), "chapter_cache_mb",
            default_quota_mb, clearChapterCache, _("章节缓存"))
        local comic_row = quotaRow(_("前端漫画预缓存额度"), "comic_cache_mb", 128,
            clearComicCache, _("漫画缓存"), { 64, 128, 256 })
        local novel_usage, usage_total_tw, usage_detail_tw = usageBlock(novelUsageTexts)
        local comic_usage = usageBlock(comicUsageTexts)
        if Autotest.enabled() then
            self._cache_ui = {
                usage_total = function() return usage_total_tw and usage_total_tw.text end,
                usage_detail = function() return usage_detail_tw and usage_detail_tw.text end,
                usage_now = function() return novelUsageTexts(computeUsage()) end,
                clear_chapter = clearChapterCache,
                clear_comic = clearComicCache,
                refresh_usage = function() return refreshUsageAsync() end,
                press_clear_chapter = function()
                    Safe.safe(function() clear_chapter_btn:onTap() end)
                end,
                confirm_clear_chapter = function()
                    local act = pending_clear_action
                    pending_clear_action = nil
                    if act then Safe.safe(act) end
                end,
            }
        end
        local function mkStepBtn(text, cb)
            return Button:new{
                text = text, text_font_face = "cfont", text_font_size = 22,
                text_font_bold = true, bordersize = 1, radius = 6,
                width = step_btn_w, height = seg_h,
                callback = cb,
            }
        end
        local function stepperRow(label_text, key, default_v, min_v, max_v, suffix)
            local cur = tonumber(SHARED.services.settings_log.getSetting(self, key, tostring(default_v))) or default_v
            if cur < min_v then cur = min_v elseif cur > max_v then cur = max_v end
            local w_widget
            local row
            local function setVal(v)
                v = math.max(min_v, math.min(max_v, v))
                SHARED.services.settings_log.saveSetting(self, key, tostring(v))
                if w_widget and w_widget.setText then
                    Safe.safe(function()
                        w_widget:setText(tostring(v) .. (suffix or ""))
                        w_widget:getSize()
                    end)
                    refreshDialog(Repaint.region_of(row and row[3]))
                else
                    refreshDialog()
                end
            end
            local function curVal()
                return math.max(min_v, math.min(max_v,
                    tonumber(SHARED.services.settings_log.getSetting(self, key, tostring(default_v))) or default_v))
            end
            w_widget = TextWidget:new{
                text = tostring(cur) .. (suffix or ""), face = face_row, bold = true,
                fgcolor = Blitbuffer.COLOR_BLACK,
            }
            row = ctlRow(label_text, HorizontalGroup:new{ align = "center",
                mkStepBtn("－", function() setVal(curVal() - 1) end),
                CenterContainer:new{ dimen = Geom:new{ w = value_w, h = row_h }, w_widget },
                mkStepBtn("＋", function() setVal(curVal() + 1) end),
            })
            return row
        end
        local function segRow(label_text, key, default_key, options)
            local cur = tostring(SHARED.services.settings_log.getSetting(self, key, default_key) or default_key)
            local w = math.max(Screen:scaleBySize(56),
                math.floor((ctl_w - seg_gap * (#options - 1)) / #options))
            local group = HorizontalGroup:new{ align = "center" }
            local seg_btns = {}
            local seg_row
            local function setSegActive(active_key)
                for kk, btn in pairs(seg_btns) do btn:setActive(kk == active_key) end
            end
            for i, opt in ipairs(options) do
                local k = opt.key
                local btn
                btn = SegButton:new{
                    text = opt.label, width = w, height = seg_h, active = (cur == k),
                    callback = function()
                        SHARED.services.settings_log.saveSetting(self, key, k)
                        setSegActive(k)
                        refreshDialog(Repaint.region_of(seg_row and seg_row[3]))
                    end,
                }
                seg_btns[k] = btn
                group[#group + 1] = btn
                if i < #options then
                    group[#group + 1] = HorizontalSpan:new{ width = seg_gap }
                end
            end
            seg_row = ctlRow(label_text, group)
            return seg_row
        end
        local pref_row = stepperRow(_("前端缓存预加载话数"), "comic_chapters", 1, 0, 5, _("话"))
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
        local ttl_row = segRow(_("前端目录缓存有效期"), "catalog_ttl", "1800", {
            { key = "600", label = _("10 分钟") },
            { key = "1800", label = _("30 分钟") },
            { key = "3600", label = _("1 小时") },
        })
        local rows = VerticalGroup:new{ align = "left" }
        rows[#rows + 1] = groupTitle(_("小说"))
        rows[#rows + 1] = card({ stepper_row, quota_row, novel_usage })
        rows[#rows + 1] = groupTitle(_("漫画"))
        rows[#rows + 1] = card({ pref_row, budget_row, pages_row, comic_row, comic_usage })
        rows[#rows + 1] = groupTitle(_("目录"))
        rows[#rows + 1] = card({ ttl_row, depth_row })
        rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(12) }
        rows[#rows + 1] = TextBoxWidget:new{
            text = _("改完立即生效并保存。额度按「最近使用」回收，只删旧缓存，不动章节进度。"),
            face = face_hint, fgcolor = Blitbuffer.COLOR_GRAY_6,
            width = inner_w, alignment = "left",
        }
        dialog = MB.card_panel{
            title = _("缓存管理"), rows = rows,
            inner_w = inner_w, pad = pad, sh = sh, W = W,
            face_title = face_title, edge = true,
            gap_top = pad,
            gap_bottom = 0,
            on_close = closeSelf,
        }
        local co_open = SHARED.services.comic_open
        local cur_book = SHARED.session:get("book")
        if co_open and co_open.scheduleTrim and cur_book then
            co_open.scheduleTrim(self, cur_book, tonumber(SHARED.session:get("index")) or 1, true)
            Timer.fire("cache.quota_usage", 2.5, function() refreshUsageAsync() end, Timer.app_scope())
        end
        Timer.next_tick(function() refreshUsageAsync() end, Timer.app_scope())
    end
end
return M
