local M = {}
function M.attach(CatalogView, deps)
    local ctx = deps
    local Safe, CacheStates, CacheTick, Timer = ctx.Safe, ctx.CacheStates, ctx.CacheTick, ctx.Timer
    local Perf, Repaint, T, _ = ctx.Perf, ctx.Repaint, ctx.T, ctx.gettext
    local scaled, Geom, ChapterRow = ctx.scaled, ctx.Geom, ctx.ChapterRow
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
        local label = self.chapterLabel(ch.title)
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
    local tick = function()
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
    end
    tick = (self.lifecycle and self.lifecycle.bind and self.lifecycle.bind(self.lifecycle_scope, tick)) or tick; Timer.after(self._cache_tick_key, interval_this, tick, self.lifecycle_scope)
end
    return M
end
return M
