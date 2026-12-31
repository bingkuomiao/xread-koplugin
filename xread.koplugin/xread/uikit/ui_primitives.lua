-- 共享 widget 原语：可点击容器、偏移容器、圆角封面、定尺白框。 各视图统一复用；reader_skin.lua 的 fixed_frame 默认背景不同，单独保留。
local Safe = require("xread.core.err").scope("uiprimitives")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local ffi = require("ffi")
local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local Widget = require("ui/widget/widget")
local TextWidget = require("ui/widget/textwidget")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local ffiutil = require("ffi/util")
local ImageWidget = require("ui/widget/imagewidget")
local Memory = require("xread.uikit.memory")
local Tokens = require("xread.uikit.tokens")
local Timer = require("xread.core.timer")
local Idle = require("xread.core.idle")
local M = {}
M.is_low_memory = Memory.is_low
-- ---------- 偏移容器（绝对坐标布局） ----------
local OffsetContainer = WidgetContainer:extend{x_off = 0, y_off = 0}
function OffsetContainer:getSize() return self[1]:getSize() end
function OffsetContainer:paintTo(bb, x, y)
    self[1]:paintTo(bb, x + self.x_off, y + self.y_off)
end
M.OffsetContainer = OffsetContainer
function M.offset(x_off, y_off, child)
    return OffsetContainer:new{x_off = x_off, y_off = y_off, child}
end
-- ---------- 可点击容器 ---------- 支持 dimen 已知或 width/height + widget 居中；0.7.13 起同帧跨控件防穿透。
local LAST_TAP = { at = 0, x = -1, y = -1, frame = -1 }
local CROSS_TAP_WINDOW = 0.15
local function cross_tap_blocked(gx, gy, now)
    if (now - (LAST_TAP.at or 0)) > CROSS_TAP_WINDOW then return false end
    if Idle.frame() ~= LAST_TAP.frame then return false end
    if math.abs(gx - (LAST_TAP.x or 0)) <= 1 and math.abs(gy - (LAST_TAP.y or 0)) <= 1 then
        return false       -- 同一坐标：交给控件自己的 debounce
    end
    return true
end
local TapBox = InputContainer:extend{
    dimen = nil,
    width = nil,    height = nil,
    widget = nil,
    callback = nil,
    hold_callback = nil,
    enabled = true,
    debounce = 0,
    _hold_handled = false,
}
function TapBox:init()
    local w = tonumber(self.width) or (self.dimen and self.dimen.w) or 1
    local h = tonumber(self.height) or (self.dimen and self.dimen.h) or 1
    self.dimen = Geom:new{w = w, h = h}
    if self.widget then
        self[1] = CenterContainer:new{dimen = Geom:new{w = w, h = h}, self.widget}
        self.widget = nil
    end
    self.ges_events = {TapSelect = {GestureRange:new{ges = "tap", range = self.dimen}}}
    if self.hold_callback then
        self.ges_events.HoldSelect = {GestureRange:new{ges = "hold", range = self.dimen}}
        self.ges_events.HoldReleaseSelect = {GestureRange:new{ges = "hold_release", range = self.dimen}}
    end
end
function TapBox:getSize() return Geom:new{w = self.dimen.w, h = self.dimen.h} end
function TapBox:paintTo(bb, x, y)
    -- 把实际绘制位置写回 dimen，让 GestureRange 命中区跟随布局。
    self.dimen.x, self.dimen.y = x, y
    if self[1] then self[1]:paintTo(bb, x, y) end
end
function TapBox:onTapSelect(_, ges)
    local now = ffiutil.gettime()
    if self._hold_handled then
        local held = tonumber(self._hold_handled_at) or now
        self._hold_handled = false
        self._hold_handled_at = nil
        if now - held <= 0.6 then return true end
    end
    if self.enabled == false then return true end
    -- 用墙上时钟做双击防抖（os.clock 在 UI 卡住时几乎不走）。
    local gx = tonumber(ges and ges.pos and ges.pos.x) or tonumber(self.dimen.x) or 0
    local gy = tonumber(ges and ges.pos and ges.pos.y) or tonumber(self.dimen.y) or 0
    if cross_tap_blocked(gx, gy, now) then
        logger.warn("xread tap_cross blocked", tostring(gx) .. "," .. tostring(gy))
        return true
    end
    LAST_TAP.at, LAST_TAP.x, LAST_TAP.y, LAST_TAP.frame = now, gx, gy, Idle.frame()
    local window = tonumber(self.debounce) or 0
    if window > 0 then
        if now < (tonumber(self._tap_block_until) or 0) then return true end
        self._tap_block_until = now + window
    end
    if self.callback then self.callback(self.dimen:copy(), ges) end
    return true
end
function TapBox:onHoldSelect()
    if not self.hold_callback then return false end
    self._hold_handled = true
    self._hold_handled_at = ffiutil.gettime()
    self.hold_callback(self.dimen:copy())
    return true
end
function TapBox:onHoldReleaseSelect()
    if not self._hold_handled then return false end
    self._hold_handled = false
    self._hold_handled_at = nil
    local window = tonumber(self.debounce) or 0
    if window > 0 then self._tap_block_until = ffiutil.gettime() + window end
    return true
end
function TapBox:onFocusLost()
    self._hold_handled = false
    self._hold_handled_at = nil
    return false
end
function TapBox:resetTransient()
    self._hold_handled = false
    self._hold_handled_at = nil
    self._tap_block_until = nil
end
M.TapBox = TapBox
-- 定尺可点卡片：盒子大小固定，子控件居中。
function M.tappable(width, height, child, callback, hold_callback, opts)
    opts = opts or {}
    local box = TapBox:new{
        dimen = Geom:new{w = width, h = height},
        callback = callback,
        hold_callback = hold_callback,
        debounce = opts.debounce,
        enabled = opts.enabled,
    }
    box[1] = CenterContainer:new{dimen = Geom:new{w = width, h = height}, child}
    return box
end
-- ---------- 圆角封面：只削四角，ink_boost 用 darkenRect 轻微提对比 ----------
local RoundedImage = WidgetContainer:extend{width = 1, height = 1, radius = 0, ink_boost = 0}
function RoundedImage:getSize()
    return Geom:new{w = self.width, h = self.height}
end
function RoundedImage:paintTo(bb, x, y)
    if self[1] then self[1]:paintTo(bb, x, y) end
    local boost = math.max(0, math.min(.18, tonumber(self.ink_boost) or 0))
    if boost > 0 and bb and type(bb.darkenRect) == "function" then
        Safe.safe(bb.darkenRect, bb, x, y, self.width, self.height, boost)
    end
    local r = math.max(0, math.min(math.floor(self.radius or 0), math.floor(math.min(self.width, self.height) / 2)))
    if r <= 1 or not bb or type(bb.paintRect) ~= "function" then return end
    for row = 0, r - 1 do
        local dy = r - row
        local inside = math.sqrt(math.max(0, r * r - dy * dy))
        local inset = math.max(0, math.floor(r - inside + .5))
        if inset > 0 then
            bb:paintRect(x, y + row, inset, 1, Blitbuffer.COLOR_WHITE)
            bb:paintRect(x + self.width - inset, y + row, inset, 1, Blitbuffer.COLOR_WHITE)
            bb:paintRect(x, y + self.height - 1 - row, inset, 1, Blitbuffer.COLOR_WHITE)
            bb:paintRect(x + self.width - inset, y + self.height - 1 - row, inset, 1, Blitbuffer.COLOR_WHITE)
        end
    end
end
M.RoundedImage = RoundedImage
function M.rounded_image(width, height, radius, ink_boost, child)
    return RoundedImage:new{
        width = width,
        height = height,
        radius = radius,
        ink_boost = ink_boost,
        child,
    }
end
-- ---------- 封面图：首页/书架共用；normal 档内存 LRU + 原始灰度 BB8 旁路缓存 ---------- 0.8.5：冷启动封面灰度 PNG 直解为 BB8，并落 <png>.<w>x<h>.bb8 旁路；低内存不存内存 LRU。
local cover_cache, cover_seq, cover_count = {}, 0, 0
local function cover_cache_limit() return Memory.is_low() and 0 or 32 end
local function cover_sig(path)
    local a = lfs.attributes(path)
    return a and (tostring(a.modification or 0) .. ":" .. tostring(a.size or 0)) or nil,
        tonumber(a and a.modification or 0) or 0
end
local function cover_release(key) cover_cache[key] = nil; cover_count = cover_count - 1 end
local function cover_cached(path, width, height, sig)
    local key = path .. "\0" .. tostring(width) .. "x" .. tostring(height)
    local entry = cover_cache[key]
    if entry and entry.sig == sig then
        cover_seq = cover_seq + 1; entry.seq = cover_seq
        return ImageWidget:new{image = entry.bb, image_disposable = false,
            width = width, height = height, use_legacy_image_scaling = false}, key
    end
    if entry then cover_release(key) end
    return nil, key
end
local function cover_raw_path(path, width, height) return path .. "." .. width .. "x" .. height .. ".bb8" end
local function cover_raw_load(path, width, height, mtime)
    local rp = cover_raw_path(path, width, height)
    local a = lfs.attributes(rp)
    if not a or tonumber(a.size or -1) ~= width * height or tonumber(a.modification or 0) < mtime then return nil end
    local f = io.open(rp, "rb"); if not f then return nil end
    local data = f:read("*a"); f:close()
    if not data or #data ~= width * height then return nil end
    local ok, bb = Safe.safe(function() return Blitbuffer.fromstring(width, height, Blitbuffer.TYPE_BB8, data, width) end)
    return ok and bb or nil
end
local function cover_raw_save(path, width, height, bb)
    if not bb or bb:getWidth() ~= width or bb:getHeight() ~= height or bb:getType() ~= Blitbuffer.TYPE_BB8 or bb.stride ~= width then return end
    local rp = cover_raw_path(path, width, height)
    local tmp = rp .. ".tmp"
    local f = io.open(tmp, "wb")
    if not f then return end
    local okw = f:write(ffi.string(bb.data, width * height))
    local okc = f:close()
    if okw and okc and os.rename(tmp, rp) then return end
    Safe.probe(os.remove, tmp)
end
local png_mod
local function cover_gray_bb(path, width, height)
    if png_mod == nil then local ok, mod = Safe.probe(require, "ffi/png"); png_mod = ok and mod or false end
    if not png_mod then return nil end
    local ok, bb = Safe.safe(function()
        local okd, d = png_mod.decodeFromFile(path, 1)
        if not okd or not d then return nil end
        if d.ncomp ~= 1 or d.width ~= width or d.height ~= height then
            Safe.safe(function() ffi.C.free(d.data) end); return nil
        end
        local b = Blitbuffer.new(d.width, d.height, Blitbuffer.TYPE_BB8, d.data, d.width)
        b:setAllocated(1); return b
    end)
    return ok and bb or nil
end
function M.cover(path, width, height, opts)
    opts = opts or {}
    path = tostring(path or "")
    if path == "" then return nil end
    local Perf, t0
    if opts.perf then Perf = require("xread.core.perf"); t0 = Perf.now_ms() end
    local use_cache = cover_cache_limit() > 0
    local all_sig, mtime = cover_sig(path)
    local sig = use_cache and all_sig or nil
    local image, key
    if sig then image, key = cover_cached(path, width, height, sig) end
    local ok, created_ok = true, image ~= nil
    if not image then
        local bb = cover_raw_load(path, width, height, mtime)
        if not bb then bb = cover_gray_bb(path, width, height); if bb then cover_raw_save(path, width, height, bb) end end
        if bb then
            local keep = sig and key
            ok = Safe.safe(function()
                image = ImageWidget:new{image = bb, image_disposable = not keep, width = width, height = height, use_legacy_image_scaling = false}
                image:getSize()
            end)
            if not image then Safe.safe(function() bb:free() end) end
        end
        if not image then
            ok = Safe.safe(function()
                image = ImageWidget:new{file = path, width = width, height = height, use_legacy_image_scaling = false, file_do_cache = false}
                image:getSize(); cover_raw_save(path, width, height, image._bb)
            end)
        end
        if ok and image and sig and key then
            local limit = cover_cache_limit()
            while cover_count >= limit do
                local old_key, old
                for k, e in pairs(cover_cache) do
                    if not old or e.seq < old.seq then old_key, old = k, e end
                end
                if not old_key then break end
                cover_release(old_key)
            end
            image._bb_disposable = false
            cover_seq = cover_seq + 1
            cover_cache[key] = {bb = image._bb, sig = sig, seq = cover_seq}
            cover_count = cover_count + 1
        end
    end
    if not ok or not image then
        if image and type(image.free) == "function" then Safe.safe(image.free, image) end
        if Perf then Perf.add(opts.perf, Perf.now_ms() - t0, "failed") end
        return nil
    end
    if Perf then Perf.add(opts.perf, Perf.now_ms() - t0, created_ok and "cached" or "ok") end
    return M.rounded_image(width, height, Tokens.rd("md", 5, 13), tonumber(opts.ink_boost) or .08,
        CenterContainer:new{dimen = Geom:new{w = width, h = height}, image})
end
-- ---------- 描边徽标：只建 2 个 TextWidget，绘制时按 8 方向偏移白色描边 ----------
local BADGE_OFFSETS = {{-1,0},{1,0},{0,-1},{0,1},{-1,-1},{-1,1},{1,-1},{1,1}}
local BadgeOutline = Widget:extend{width=1, height=1, text="", face=nil, radius=nil}
function BadgeOutline:init()
    self.dimen = Geom:new{w = math.max(1, self.width), h = math.max(1, self.height)}
    self._radius = math.max(2, tonumber(self.radius) or math.floor(math.min(self.width, self.height) / 8))
    self._white = TextWidget:new{text = self.text, face = self.face, bold = true, fgcolor = Blitbuffer.COLOR_WHITE}
    self._black = TextWidget:new{text = self.text, face = self.face, bold = true, fgcolor = Blitbuffer.COLOR_BLACK}
end
function BadgeOutline:getSize() return self.dimen end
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
    if self._white then Safe.safe(self._white.free, self._white); self._white = nil end
    if self._black then Safe.safe(self._black.free, self._black); self._black = nil end
end
function M.outlined_badge(text, width, height, face, radius)
    return BadgeOutline:new{text = text, width = width, height = height, face = face, radius = radius}
end
-- ---------- 定尺白框 ---------- 尺寸写死的 FrameContainer：宽度不受内容影响，内容居中。 options: bordersize / padding / margin / radius / background / color
function M.frame(width, height, options, content)
    options = options or {}
    local border = tonumber(options.bordersize) or 0
    local padding = tonumber(options.padding) or 0
    local margin = tonumber(options.margin) or 0
    local inset = border + padding + margin
    return FrameContainer:new{
        bordersize = border,
        radius = options.radius or 0,
        padding = padding,
        margin = margin,
        background = options.background,
        color = options.color or Blitbuffer.COLOR_BLACK,
        CenterContainer:new{
            dimen = Geom:new{
                w = math.max(1, width - inset * 2),
                h = math.max(1, height - inset * 2),
            },
            content or Widget:new{dimen = Geom:new{w = 1, h = 1}},
        },
    }
end
-- ---------- 三态按钮 ---------- 以前的 text_button 只有白底 + 回调，页码到头（callback=nil）看起来仍是可点的； 加载态也没有任何反馈。这里用 tokens + states 直接画，三态可区分。
local UIManager = require("ui/uimanager")
local Repaint = require("xread.uikit.repaint")
local Button = InputContainer:extend{
    width = 1, height = 1,
    kind = "secondary", state = "normal", mode = nil,
    label = "", face = nil,
    callback = nil,
    bordersize = 1, radius = 0,
    _pressed = false,
}
function Button:init()
    self.dimen = Geom:new{w = self.width, h = self.height}
    self.ges_events = {TapSelect = {GestureRange:new{ges = "tap", range = self.dimen}}}
    self._label = TextWidget:new{
        text = tostring(self.label or ""),
        face = self.face,
        bold = true,
        fgcolor = Blitbuffer.COLOR_BLACK,
    }
    self._frame = M.frame(self.width, self.height, {
        bordersize = self.bordersize,
        radius = self.radius,
        background = Blitbuffer.COLOR_WHITE,
    }, self._label)
end
function Button:_state_now()
    if self._pressed and (self.state == "normal" or self.state == "selected") then
        return "pressed"
    end
    return self.state
end
function Button:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local ok_t, Tokens = Safe.probe(require, "xread.uikit.tokens")
    local ok_s, States = Safe.probe(require, "xread.uikit.states")
    if ok_t and ok_s then
        local st = States.style(self.kind, self:_state_now(), self.mode or Tokens.default_mode())
        self._frame.background = st.bg
        self._frame.color = st.line
        self._label.fgcolor = st.fg
        if st.dim then
            self._label.alpha = 0.6
        else
            self._label.alpha = 1
        end
    end
    self._frame:paintTo(bb, x, y)
end
function Button:onTapSelect()
    if self.state == "disabled" or self.state == "loading" then return true end
    if not self.callback then return true end
    -- 先亮 100ms 再执行回调：e-ink 上能看到按压反馈，又不会让翻页明显变慢。
    self._pressed = true
    if self.dimen.x and self.dimen.y then UIManager:widgetRepaint(self, self.dimen.x, self.dimen.y) end
    Repaint.setDirty(nil, "ui", self.dimen:copy())
    Timer.fire("ui", 0.10, function()
        self._pressed = false
        if self.dimen.x and self.dimen.y then UIManager:widgetRepaint(self, self.dimen.x, self.dimen.y) end
        Repaint.setDirty(nil, "ui", self.dimen:copy())
        if self.callback then self.callback(self.dimen:copy()) end
    end, Timer.app_scope())
    return true
end
-- - opts: kind / state / mode / face / bordersize / radius
function M.button(label, width, height, callback, opts)
    opts = opts or {}
    local state = opts.state
    if not state then state = callback and "normal" or "disabled" end
    return Button:new{
        width = width, height = height,
        label = label,
        callback = callback,
        kind = opts.kind or "secondary",
        state = state,
        mode = opts.mode,
        face = opts.face,
        bordersize = opts.bordersize or 1,
        radius = opts.radius or 0,
    }
end
return M
