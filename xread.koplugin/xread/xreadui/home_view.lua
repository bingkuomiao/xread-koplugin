local _ = require("gettext")
local Device = require("device")
local Geom = require("ui/geometry")
local InputContainer = require("ui/widget/container/inputcontainer")
local OverlapGroup = require("ui/widget/overlapgroup")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local Timer = require("xread.core.timer")
local logger = require("logger")
local Config = require("xread.xreadui.config")
local UiScale = require("xread.xreadui.ui_scale")
local Memory = require("xread.xreadui.memory")
local Repaint = require("xread.xreadui.repaint")
local Perf = require("xread.core.perf")
local Screen = Device.screen
local home_generation = 0
local Cards = require("xread.home.cards")
local Layout = require("xread.home.layout")
local IconRegistry = require("xread.xreadui.icon_registry")
local Events = require("xread.home.events")
local U = require("xread.xreadui.util")

local HomeWidget = InputContainer:extend{
    name = "xread_home",
    -- 0.7.64：插件自有窗口标记。KOReader 退出（Exit 事件）时由 XRead:onExit 按此标记
    -- 把插件压在 UIManager 窗口栈上的页面一并关掉，否则窗口栈不为空，退出会被兜住。
    _xread_owned = true,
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


function HomeWidget:_rebuild()
    local sp = Perf.seg("home_build")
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
    children[#children + 1] = Cards.background(m.sw, m.sh)
    self:_build_header(children, m)
    sp("header")
    local compact = tostring(self.opts.layout_style or "standard") == "compact"
    local static_body_layer = OverlapGroup:new{dimen = self.dimen:copy(), allow_mirroring = false}
    self:_build_sections(static_body_layer, m, compact, "static")
    sp("static")
    children[#children + 1] = static_body_layer
    self._static_body_layer = static_body_layer
    self._static_body_layer_index = #children
    local section_layer = OverlapGroup:new{dimen = self.dimen:copy(), allow_mirroring = false}
    self._building_shelf_slots={}
    self:_build_sections(section_layer, m, compact, "section")
    sp("section")
    local section_slots=self._building_shelf_slots
    self._building_shelf_slots=nil
    children[#children + 1] = section_layer
    self._section_layer = section_layer
    self._section_book_slots=section_slots
    self._section_layer_index = #children
    self:_remember_section_layer(self:_section_cache_id(self.opts),section_layer,self.section_dimen,section_slots)
    local previous = self[1]
    self[1] = children
    if previous and previous ~= children and previous.free then Cards.guard(previous.free, previous) end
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
    UIManager:setDirty(self, function() return "ui", region end)
    return true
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
                -- 0.6.267（#2）：还被遮挡（例如书架仍盖在上面）就别再排下一次重试，
                -- 否则整个书架会话每 0.35s 空转一次；揭开时由 returnToHome 显式重绘。
                if foreground_over_home(self) then
                    self._miu_occluded_stale = true
                    return
                end
                self:_mark_dirty("page")
            end
            self._miu_occluded_dirty_task=task
            Timer.after(Timer.key_for(self, "occluded"), .35, task)
        end
        return
    end
    local region
    if kind == "section" then region = self.section_dimen
    elseif kind == "header" then region = self.header_dimen
    elseif kind == "content" then region = self.content_dimen
    elseif kind == "page" then region = self.dimen
    else
        -- 未分区的整页更新（例如 showHome 原地刷新）也走 ui 区域刷新；
        -- 不再无条件整屏 full（e-ink 每次 full 都是一次黑闪）。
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
                Repaint.setDirty(self, Repaint.full_mode(), clean_region)
                logger.info("[XRead][HomeSwitchPerf] quality cleanup","delay_ms=",tostring(math.floor(clean_delay*1000+.5)))
            end
            self._section_clean_refresh_task=task
            -- 同一视图快速连切页签时，只有最后一次的「补一次全刷」需要保留。
            -- 统一交给 Repaint.debounce，连撤销次数一起记进 stats。
            Repaint.debounce("home.clean." .. tostring(self), clean_delay, task)
        else
            UIManager:setDirty(self,function() return "ui",region end)
        end
    else
        Repaint.setDirty(self, "ui", self.dimen or nil)
    end
end

function HomeWidget:update(opts, refresh_kind)
    local previous_region
    if refresh_kind == "section" and self.section_dimen then previous_region = self.section_dimen:copy()
    elseif refresh_kind == "header" and self.header_dimen then previous_region = self.header_dimen:copy()
    elseif refresh_kind == "content" and self.content_dimen then previous_region = self.content_dimen:copy()
    elseif refresh_kind == "page" and self.dimen then previous_region = self.dimen:copy() end
    -- 0.6.293：局部刷新传进来的是「补丁」而不是「全量 opts」（如统计卡算完只传
    -- {local_stats=...}）。原来直接整表替换，会把 title/account_name/shelf_books
    -- 等字段全丢掉，_rebuild() 于是回落到默认值：标题变外部品牌名、账号变「未登录」、
    -- 书架变空态。这里改成浅合并，补丁只覆盖自己带的键。
    if opts then
        local merged = {}
        local base = self.opts or {}
        for k, v in pairs(base) do merged[k] = v end
        for k, v in pairs(opts) do merged[k] = v end
        self.opts = merged
    else
        self.opts = self.opts or {}
    end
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
    -- 0.7.66：Wi-Fi 只剩纯图标，SSID 不再进顶栏，所以也没有「SSID 变长要重排」的
    -- 特例分支了（原来这里要整块重建 header）。旧调用方仍带 wifi_text 时忽略即可。
    local refs=type(self._header_text_refs)=="table" and self._header_text_refs or {}
    local dimens=type(self._header_field_dimens)=="table" and self._header_field_dimens or {}
    local mapping={
        account_name={ref="account",default="未登录"},
        sync_text={ref="sync",default="已连接"},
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
            -- 0.7.66：昵称格固定三个中文字符宽，增量改文字时也要先截断，
            -- 否则 setText 会把长昵称画成「昵称…」，与整块重建的结果不一致。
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
    logger.info("[XRead][HomeSwitch] layer",
        "key=",tostring(cache_id or "none"),"cache_hit=",tostring(cache_hit),
        "ms=",tostring(math.floor((os.clock()-started)*1000+.5)))
    logger.info("[XRead][HomeSwitchPerf] section patched",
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

function HomeWidget:updateBook(book_id)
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

function HomeWidget:init()
    self.key_events = self.key_events or {}
    local function addKey(name, keys)
        local list = self.key_events[name] or {}
        for _i, k in ipairs(keys or {}) do
            if k ~= nil and k ~= "" then list[#list + 1] = { k } end
        end
        self.key_events[name] = list
    end
    addKey("ShelfNext", { "Right" })
    addKey("ShelfPrevious", { "Left" })
    if Device:hasKeys() then
        if Device.input and Device.input.group and Device.input.group.Back then
            self.key_events.Back = {{Device.input.group.Back}}
        end
        self.key_events.Menu = {{"Menu"}}
        self.key_events.Home = {{"Home"}}
        if Device.input and Device.input.group then
            if Device.input.group.PgFwd then addKey("ShelfNext", Device.input.group.PgFwd) end
            if Device.input.group.PgBack then addKey("ShelfPrevious", Device.input.group.PgBack) end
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
    -- 0.6.276：首页是第 0 页，PgBack 没有上一页，不动作（与左箭头/向左滑一致）。
    return true
end

function HomeWidget:onMenu()
    self:_notify_resume_interaction("menu")
    logger.info("[XRead][Home] physical menu")
    if self.opts and self.opts.on_menu then self.opts.on_menu() end
    return true
end
function HomeWidget:onBack()
    self:_notify_resume_interaction("back")
    if self.opts and self.opts.on_back then
        local ok,handled=Cards.guard(self.opts.on_back)
        if ok and handled==true then
            logger.info("[XRead][Home] back handled by current section")
            return true
        end
    end
    -- The XRead home is the root page. Back must not leak to FileManager.
    logger.info("[XRead][Home] back consumed at root")
    return true
end
function HomeWidget:onHome()
    self:_notify_resume_interaction("home")
    logger.info("[XRead][Home] home consumed at root")
    return true
end

function HomeWidget:onSetDimensions()
    return self:_schedule_dimension_refresh()
end
function HomeWidget:_close_rotation_transients()
    local stack = UIManager._window_stack or {}
    for index = #stack, 1, -1 do
        local widget = stack[index] and stack[index].widget or nil
        if widget and widget ~= self and widget._xread_transient == true
            and widget.name ~= "xread_full_shelf"
            and UIManager:isWidgetShown(widget) then
            Cards.guard(UIManager.close, UIManager, widget)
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
        Timer.cancel(Timer.key_for(self, "dimension"))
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
            Timer.after(Timer.key_for(self, "dimension"), .12, task)
            return
        end
        self._dimension_refresh_task=nil
        local changed=self:_commit_pending_dimensions(false)
        if changed then Repaint.setDirty(self, Repaint.full_mode()) end
        logger.info("[XRead][Rotation] home committed",
            "samples=",tostring(attempts),"changed=",tostring(changed),
            "size=",tostring(sw).."x"..tostring(sh),"rotation=",tostring(rotation))
    end
    self._dimension_refresh_task=task
    Timer.after(Timer.key_for(self, "dimension"), .30, task)
    return true
end
function HomeWidget:onScreenResize() return self:_schedule_dimension_refresh() end
function HomeWidget:onRotation() return self:_schedule_dimension_refresh() end

function HomeWidget:onCloseWidget()
    self._miu_closed = true
    self._dimension_refresh_generation=(tonumber(self._dimension_refresh_generation) or 0)+1
    if self._dimension_refresh_task then Timer.cancel(Timer.key_for(self, "dimension")); self._dimension_refresh_task=nil end
    -- 补刷任务本身由 Repaint.debounce 排期，撤销同样走 Repaint（0.6.266）
    self._section_clean_refresh_task=nil
    Repaint.cancel("home.clean." .. tostring(self))
    if self._miu_occluded_dirty_task then Timer.cancel(Timer.key_for(self, "occluded")); self._miu_occluded_dirty_task=nil end
    self:_clear_inactive_section_cache()
    if live_widget == self then live_widget = nil end
    if self.opts and self.opts.on_close then Cards.guard(self.opts.on_close, self) end
end

local HomeView = {}local function stacked_home_widgets()
    local rows = {}
    for _, window in ipairs(UIManager._window_stack or {}) do
        local widget = window and window.widget or nil
        if widget and widget.name == "xread_home" and not widget._miu_closed then rows[#rows + 1] = widget end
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
            Cards.guard(UIManager.close, UIManager, widget)
            closed = closed + 1
        end
    end
    if closed > 0 then logger.warn("[XRead][Home] duplicate roots removed", tostring(closed)) end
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
    live_widget._section_clean_refresh_task=nil
    Repaint.cancel("home.clean." .. tostring(live_widget))
    -- Reader keeps only the currently visible lightweight shell. Inactive
    -- rendered section layers (and their cover surfaces) are released here.
    if type(live_widget._clear_inactive_section_cache)=="function" then live_widget:_clear_inactive_section_cache() end
    logger.info("[XRead][HomeShell] parked light","active_section=",tostring(live_widget.opts and live_widget.opts.section_cache_key or ""))
    return true
end
function HomeView.suspend()
    if not HomeView.is_shown() then return false end
    live_widget._miu_device_suspended=true
    live_widget._dimension_refresh_generation=(tonumber(live_widget._dimension_refresh_generation) or 0)+1
    if live_widget._dimension_refresh_task then
        Timer.cancel(Timer.key_for(live_widget, "dimension"))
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
    -- 鼠标指针在这几帧里看不见。非 e-ink 降到 ui（整屏照样重画，但不走全刷波形）。
    -- 0.7.90：e-ink 回首页走非闪整屏（[partial]），不再 full 反相黑屏；
    -- 模拟器仍 ui（强制 XREAD_REPAINT_MODE 时沿用强制值）。
    local mode = Repaint.transition_mode()
    if skip_dirty~=true then Repaint.setDirty(live_widget, mode)
    elseif rebuilt then Repaint.setDirty(live_widget, mode) end
    Cards.guard(function() logger.info("[XRead][HomePaint] mode=" .. mode .. " rebuilt=" .. tostring(rebuilt)) end)
    return true
end
-- FileManager is recreated after ReaderUI closes so KOReader's docless
-- plugins (including Gesture Manager) remain alive beneath XRead. Move the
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
    Repaint.setDirty(live_widget, Repaint.transition_mode())
    return true
end

function HomeView.close(full_refresh)
    HomeView.prune_duplicates()
    if live_widget and not live_widget._miu_closed then UIManager:close(live_widget) end
    live_widget = nil
    if full_refresh == true then
        local mode = Repaint.full_mode()
        Timer.after("home.view.close_full", .04, function()
            if UIManager._exit_code == nil then Repaint.setDirty("all", mode) end
        end)
    end
end
function HomeView.refresh(kind)
    if not HomeView.is_shown() then return false end
    local ok, err = Cards.guard(live_widget.update, live_widget, live_widget.opts or {}, kind or "content")
    if not ok then logger.warn("[XRead][Home] refresh failed", tostring(err)); return false end
    return true
end
function HomeView.update_header(fields)
    if not HomeView.is_shown() or not live_widget.updateHeader then return false end
    local ok, updated = Cards.guard(live_widget.updateHeader, live_widget, fields or {})
    if not ok then logger.warn("[XRead][Home] header update failed", tostring(updated)); return false end
    return updated~=false
end
function HomeView.update_time(text)
    if not HomeView.is_shown() or not live_widget.updateDashboard then return false end
    local ok, updated = Cards.guard(live_widget.updateDashboard, live_widget, {clock_text=tostring(text or "--:--")})
    if not ok then logger.warn("[XRead][Home] clock update failed", tostring(updated)); return false end
    return updated~=false
end
function HomeView.update_dashboard(fields)
    if not HomeView.is_shown() or not live_widget.updateDashboard then return false end
    local ok, updated = Cards.guard(live_widget.updateDashboard, live_widget, fields or {})
    if not ok then logger.warn("[XRead][Home] dashboard update failed", tostring(updated)); return false end
    return updated~=false
end
function HomeView.update_section(opts)
    if not HomeView.is_shown() or not live_widget.updateSection then return false end
    local ok, err = Cards.guard(live_widget.updateSection, live_widget, opts or {})
    if not ok then logger.warn("[XRead][Home] section update failed", tostring(err)); return false end
    return true
end
function HomeView.shelf_thumbnail_size(oversample)
    if HomeView.is_shown() and live_widget then
        local slots=type(live_widget._section_book_slots)=="table" and live_widget._section_book_slots or {}
        for _,slot in pairs(slots) do
            if slot and tonumber(slot.w) and tonumber(slot.h) then
                return Cards.shelf_cover_target_size(slot.w,slot.h,oversample)
            end
        end
    end
    -- Conservative 4-column fallback used before the first shelf slots exist.
    local sw,sh=Screen:getWidth(),Screen:getHeight()
    local card_w=math.max(1,math.floor(sw/4))
    local card_h=math.max(1,math.floor(sh*.30))
    return Cards.shelf_cover_target_size(card_w,card_h,oversample)
end

function HomeView.update_book(book_id)
    if not HomeView.is_shown() or not live_widget.updateBook then return false end
    local ok, updated = Cards.guard(live_widget.updateBook, live_widget, book_id)
    if not ok then logger.warn("[XRead][Home] book update failed", tostring(updated)); return false end
    return updated==true
end
function HomeView.update_hero(hero)
    if not HomeView.is_shown() or not live_widget.updateHero then return false end
    local ok, updated = Cards.guard(live_widget.updateHero, live_widget, hero)
    if not ok then logger.warn("[XRead][Home] hero update failed", tostring(updated)); return false end
    return updated~=false
end
function HomeView.show(opts, refresh_kind)
    opts = opts or {}
    HomeView.prune_duplicates()
    if HomeView.is_shown() then
        local ok, err = Cards.guard(live_widget.update, live_widget, opts, refresh_kind)
        if ok then return live_widget end
        logger.warn("[XRead][Home] in-place update failed", tostring(err))
    end
    if live_widget and not live_widget._miu_closed then
        live_widget._miu_superseded = true
        live_widget._miu_suppress_restore = true
        UIManager:close(live_widget)
    end
    local ok, widget = Cards.guard(HomeWidget.new, HomeWidget, {opts = opts})
    if not ok or not widget then
        logger.err("[XRead][Home] build failed", tostring(widget))
        return nil, tostring(widget)
    end
    home_generation = home_generation + 1
    widget._miu_home_generation = home_generation
    widget._miu_resume_interaction_callback=opts.on_interaction
    widget._miu_resume_waiting_interaction=false
    live_widget = widget
    -- 强制时才按强制波形上屏，用来出三档对照基线。
    local force = os.getenv("XREAD_REPAINT_MODE")
    local show_mode = "ui"
    if force == "full" or force == "ui" or force == "partial" then show_mode = force end
    UIManager:show(widget, show_mode, widget.dimen)
    Cards.guard(function()
        logger.info("[XRead][HomePaint] mode=" .. show_mode .. " gen=" .. tostring(home_generation))
    end)
    HomeView.prune_duplicates()
    return widget
end
-- 0.6.282：events层装配（模块函数挂回 HomeWidget）
HomeWidget._notify_resume_interaction = Events._notify_resume_interaction
HomeWidget.handleEvent = Events.handleEvent
HomeWidget._register_top_swipe = Events._register_top_swipe
HomeWidget._open_quick_panel_from_gesture = Events._open_quick_panel_from_gesture
HomeWidget.onHomeQuickPanelSwipe = Events.onHomeQuickPanelSwipe
HomeWidget.onHomeQuickPanelPanRelease = Events.onHomeQuickPanelPanRelease
HomeWidget.onHomeShelfSwipe = Events.onHomeShelfSwipe


-- 0.6.282：layout层装配（模块函数挂回 HomeWidget）
HomeWidget._add = Layout._add
HomeWidget._metrics = Layout._metrics
HomeWidget._build_header = Layout._build_header
HomeWidget._build_dashboard = Layout._build_dashboard
HomeWidget._grid_geometry = Layout._grid_geometry
HomeWidget._render_grid = Layout._render_grid
HomeWidget._build_landscape_sections = Layout._build_landscape_sections
HomeWidget._portrait_hero_height = Layout._portrait_hero_height
HomeWidget._build_portrait_hero = Layout._build_portrait_hero
HomeWidget._build_sections = Layout._build_sections
HomeWidget._section_cache_id = Layout._section_cache_id
HomeWidget._clear_inactive_section_cache = Layout._clear_inactive_section_cache
HomeWidget._remember_section_layer = Layout._remember_section_layer

return HomeView
