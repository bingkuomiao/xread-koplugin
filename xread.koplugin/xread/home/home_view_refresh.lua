-- xread.koplugin/xread/home/home_view_refresh.lua
-- 0.8.55 架构第四十批：首页局部刷新与清理调度（setup 注入，零内部 require）。
local logger = require("logger"); local Geom = require("ui/geometry"); local OverlapGroup = require("ui/widget/overlapgroup")
local M = {}; function M.setup(deps)
    local UIManager, Timer, UiScale, Memory, Repaint, Cards = deps.UIManager, deps.Timer, deps.UiScale, deps.Memory, deps.Repaint, deps.Cards
    local Layout, IconRegistry, U, Screen = deps.Layout, deps.IconRegistry, deps.U, deps.Screen
    local CLEAN_REFRESH_DELAY, CLEAN_REFRESH_DELAY_LOW = deps.CLEAN_REFRESH_DELAY, deps.CLEAN_REFRESH_DELAY_LOW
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
        if widget and (widget._xread_modal_surface==true
            or widget._xread_home_occluder==true) then return true end
    end
    return false
end
local function set_region_dirty(self, region)
    if foreground_over_home(self) then
        self._miu_occluded_stale = true
        return false
    end
    Repaint.setDirty(self, "ui", region)
    return true
end
function M._mark_dirty(self, kind, previous_region, skip_section_clean)
    if foreground_over_home(self) then
        -- Keep just one coalesced retry. The live Home layer may continue
        -- updating data in the meantime; repaint only after dialogs close.
        if not self._miu_occluded_dirty_task then
            local task
            task=function()
                if self._miu_occluded_dirty_task~=task then return end
                self._miu_occluded_dirty_task=nil
                -- 0.6.267（#2）：还被遮挡（例如书架仍盖在上面）就别再排下一次重试，
                -- 否则整个书架会话每 0.35s 空转一次；揭开时由 returnToHome 显式重绘。
                if foreground_over_home(self) then
                    self._miu_occluded_stale = true
                    return
                end
                self:_mark_dirty("page")
            end
            self._miu_occluded_dirty_task=task
            Timer.after(Timer.key_for(self, "occluded"), .35, task, self._lifecycle_scope)
        end
        return
    end
    local region
    if kind == "section" then region = self.section_dimen
    elseif kind == "header" then region = self.header_dimen
    elseif kind == "content" then region = self.content_dimen
    elseif kind == "page" then region = self.dimen
    else
        -- 未分区的整页更新（例如 showHome 原地刷新）也走 ui 区域刷新，不再无条件整屏 full。
        Repaint.setDirty(self, "ui", self.dimen)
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
        if kind=="section" and skip_section_clean then
            -- 返回首页的原位刷新只做当前界面局部刷新：不再排延迟 full 补刷，
            -- 否则日间 KPW3 等低内存设备约 5 秒后会在书架区域整块闪一次。
            self._section_clean_refresh_task=nil
            Repaint.cancel("home.clean." .. tostring(self))
            Repaint.setDirty(self,"ui",region)
        elseif kind=="section" then
            -- First surface uses the normal UI waveform so tab/source/page
            -- switching is responsive. A coalesced full cleanup runs only after
            -- the user stops switching, preserving final e-ink quality.
            Repaint.setDirty(self,"ui",region)
            local clean_region=region:copy()
            -- 低内存档（KPW3 等）用更长的补刷窗口：快速连切多个页签时把多次
            -- full 补刷合并成一次，少一次黑闪；补刷本身保留以清残影。
            local clean_delay=math.max(.8, Memory.is_low() and CLEAN_REFRESH_DELAY_LOW or CLEAN_REFRESH_DELAY)
            local task=function()
                if not self._lifecycle_scope or (package.loaded["xread.core.lifecycle"] and not package.loaded["xread.core.lifecycle"].alive(self._lifecycle_scope)) then return end
                self._section_clean_refresh_task=nil
                if self._miu_input_suspended==true or self._miu_device_suspended==true then return end
                if foreground_over_home(self) then
                    -- Defer the full waveform rather than corrupt the modal.
                    self:_mark_dirty("page")
                    return
                end
                Repaint.setDirty(self, Repaint.full_mode(), clean_region)
                logger.info("[XRead][HomeSwitchPerf] quality cleanup","delay_ms=",tostring(math.floor(clean_delay*1000+.5)))
            end
            self._section_clean_refresh_task=task
            -- 同一视图快速连切页签时，只有最后一次的「补一次全刷」需要保留。
            -- 统一交给 Repaint.debounce，连撤销次数一起记进 stats。
            Repaint.debounce("home.clean." .. tostring(self), clean_delay, task)
        else
            Repaint.setDirty(self,"ui",region)
        end
    else
        Repaint.setDirty(self, "ui", self.dimen or nil)
    end
end
function M.updateHeader(self, fields)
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
    -- 0.7.66：Wi-Fi 只剩纯图标，SSID 不再进顶栏，所以也没有「SSID 变长要重排」的
    -- 特例分支了（原来这里要整块重建 header）。旧调用方仍带 wifi_text 时忽略即可。
    local refs=type(self._header_text_refs)=="table" and self._header_text_refs or {}
    local dimens=type(self._header_field_dimens)=="table" and self._header_field_dimens or {}
    local mapping={
        account_name={ref="account",default="未登录"},
        sync_text={ref="sync",default="连接中"},
        battery_text={ref="battery",default="--%"},
        time_text={ref="time",default="--:--"},
    }
    if fields.bluetooth_text~=nil then self.opts.bluetooth_text=fields.bluetooth_text end
    local changed_region
    local changed=false
    local fallback=false
    local battery_icon_changed=false
    for key,spec in pairs(mapping) do
        if fields[key]~=nil then
            local value=tostring(fields[key] or "")
            local display=value~="" and value or spec.default
            -- 0.8.132：昵称格固定 3 个汉字宽，增量改文字时同样按每行 3 字折行；
            -- TextBoxWidget.setText 会重算行高，与整块重建的结果保持一致。
            if spec.ref=="account" then display=U.nickname_header_text(display) end
            if tostring(self.opts[key] or "")~=value then
                -- 0.7.83：电量跨档（33/66/100 三格）时图标要换 SVG，整条 header 局部重建。
                if spec.ref=="battery"
                        and IconRegistry.batteryKey(self.opts[key] or self.opts.battery_text)
                            ~= IconRegistry.batteryKey(value) then
                    battery_icon_changed=true
                end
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
    if battery_icon_changed and self.opts.header_visible~=false
            and not (type(self.opts.header_items)=="table" and self.opts.header_items.battery==false) then
        return self:update(self.opts,"header")
    end
    if fallback and self.opts.header_visible~=false then return self:update(self.opts,"header") end
    if not changed_region then return true end
    local safety=UiScale.dp(3,2,5)
    local x=math.max(0,(changed_region.x or 0)-safety)
    local y=math.max(0,(changed_region.y or 0)-safety)
    local right=math.min(Screen:getWidth(),(changed_region.x or 0)+(changed_region.w or 1)+safety)
    local bottom=math.min(Screen:getHeight(),(changed_region.y or 0)+(changed_region.h or 1)+safety)
    local region=Geom:new{x=x,y=y,w=math.max(1,right-x),h=math.max(1,bottom-y)}
    set_region_dirty(self, region)
    return true
end
function M.updateDashboard(self, fields)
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
    -- 0.6.294：仪表盘只剩「本地阅读」一个统计槽位。
    if fields.local_stats~=nil then
        self.opts.local_stats=fields.local_stats
        changed=true
        local slot_key="local_stats"
        local slot=slots[slot_key]
        if slot and slot.parent and slot.index and slot.w and slot.h then
            local card=Layout.dashboard_stats_card(slot.title,fields.local_stats,slot.w,slot.h,slot.callback,
                slot.expanded==true,self.opts.on_stats_page)
            local old=slot.parent[slot.index]
            slot.parent[slot.index]=Cards.OffsetContainer:new{x_off=slot.x,y_off=slot.y,card}
            if old and old~=slot.parent[slot.index] and old.free then Cards.guard(old.free,old) end
            local region=dimens[slot_key]
            if region then changed_region=changed_region and changed_region:combine(region) or region:copy() end
        else
            if self.opts.show_local_stats~=false then fallback=true end
        end
    end
    if not changed then return true end
    local mode=tostring(self.opts.embedded_stats_mode or 'both')
    local classic=self.opts.show_clock_card==false and self.opts.show_local_stats==false
    if classic and mode~='none' and fields.local_stats~=nil then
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
    -- 被全屏页/模态盖住时不刷这块区域：首页控件已更新，遮挡层关闭时
    -- UIManager 会重画下层首页；现在刷会落在遮挡页面上闪一下。
    set_region_dirty(self, region)
    return true
end
function M.updateSection(self, opts)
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
    local skip_section_clean = opts.skip_section_clean == true
    if not m or not root or sw ~= self._last_screen_w or sh ~= self._last_screen_h
        or not self._section_layer_index then
        return self:update(self.opts, "section", skip_section_clean)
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
    self:_mark_dirty("section", previous_region, skip_section_clean)
    logger.info("[XRead][HomeSwitch] layer",
        "key=",tostring(cache_id or "none"),"cache_hit=",tostring(cache_hit),
        "ms=",tostring(math.floor((os.clock()-started)*1000+.5)))
    logger.info("[XRead][HomeSwitchPerf] section patched",
        "cache_hit=",tostring(cache_hit),"cards=",tostring(#(self.opts.shelf_books or {})),
        "cpu_ms=",tostring(math.floor((os.clock()-started)*1000+.5)),
        "refresh=",skip_section_clean and "ui" or "ui_then_full")
    return self
end
function M.updateHero(self, hero)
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
        if layer.free then Cards.guard(layer.free, layer) end
        return self:update(self.opts, "content")
    end
    local old = root[self._static_body_layer_index]
    root[self._static_body_layer_index] = layer
    self._static_body_layer = layer
    if old and old ~= layer and old.free then Cards.guard(old.free, old) end
    self:_mark_dirty("content", previous_region)
    return self
end
function M.updateBook(self, book_id)
    local key=tostring(book_id or "")
    if key=="" then return false end
    -- The active layer is patched below. Only other cached layers containing
    -- this book need rebuilding; unrelated shelves keep their rendered cards.
    local cache=type(self._section_layer_cache)=="table" and self._section_layer_cache or {}
    for id,entry in pairs(cache) do
        if entry.layer~=self._section_layer and entry.slots and entry.slots[key] then
            cache[id]=nil
            if entry.layer and entry.layer.free then Cards.guard(entry.layer.free,entry.layer) end
        end
    end
    local slots=type(self._section_book_slots)=="table" and self._section_book_slots or {}
    local slot=slots[key]
    if not slot or not slot.parent or not slot.index then return false end
    local book
    for _,candidate in ipairs(self.opts.shelf_books or {}) do
        if Layout.shelf_book_key(candidate)==key then book=candidate; break end
    end
    if not book then return false end
    local old=slot.parent[slot.index]
    local replacement=Cards.OffsetContainer:new{
        x_off=slot.x,y_off=slot.y,
        Cards.shelf_book_card(book,slot.w,slot.h,self.opts.on_open_book,self.opts.on_hold_book),
    }
    slot.parent[slot.index]=replacement
    slot.book=book
    if old and old~=replacement and old.free then Cards.guard(old.free,old) end
    local safety=UiScale.dp(3,2,5)
    local x=math.max(0,slot.x-safety)
    local y=math.max(0,slot.y-safety)
    local right=math.min(Screen:getWidth(),slot.x+slot.w+safety)
    local bottom=math.min(Screen:getHeight(),slot.y+slot.h+safety)
    local region=Geom:new{x=x,y=y,w=math.max(1,right-x),h=math.max(1,bottom-y)}
    set_region_dirty(self, region)
    logger.info("[XRead][HomeBook] updated", "book=",key,"w=",tostring(slot.w),"h=",tostring(slot.h))
    return true
end
    return M
end
return M
