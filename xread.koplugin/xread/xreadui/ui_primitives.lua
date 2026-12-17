-- 共享 widget 原语：可点击容器、偏移容器、圆角封面、定尺白框。
--
-- 这些容器以前在每个视图文件里各写一份，语义还会悄悄漂移：
--   TapBox           home_view / full_shelf_view / reader_toolbar /
--                    quick_panel / reading_stats 共 5 份
--   OffsetContainer  home_view / full_shelf_view / reader_toolbar 共 3 份
--   RoundedImage     home_view / full_shelf_view 共 2 份
--   fixed_frame      home_view / full_shelf_view 共 2 份（reader_skin 那版默认
--                    背景色不同，故意保留，不走这里）
-- 全部收敛到本文件后，改一处即全部生效；各视图只做别名引入，调用点零改动。
--
-- 注意 reader_skin.lua 的 fixed_frame 没有并进来：那版把 background 默认成
-- 白色，而首页/书架这两版默认不填背景（让底层可见），合并会改变像素。
local Safe = require("xread.core.err").scope("uiprimitives")
local logger = require("logger")
local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local Widget = require("ui/widget/widget")
local WidgetContainer = require("ui/widget/container/widgetcontainer")

local U = require("xread.xreadui.util")
local ImageWidget = require("ui/widget/imagewidget")
local Memory = require("xread.xreadui.memory")
local Tokens = require("xread.xreadui.tokens")
local Timer = require("xread.core.timer")
local Idle = require("xread.core.idle")

local M = {}
M.is_low_memory = Memory.is_low

-- ---------- 偏移容器 ----------
-- 把子控件画到 (x + x_off, y + y_off)。首页/书架是「绝对坐标堆叠」的布局，
-- 全靠它把每块内容摆到算好的位置上。
local OffsetContainer = WidgetContainer:extend{x_off = 0, y_off = 0}
function OffsetContainer:getSize() return self[1]:getSize() end
function OffsetContainer:paintTo(bb, x, y)
    self[1]:paintTo(bb, x + self.x_off, y + self.y_off)
end
M.OffsetContainer = OffsetContainer

function M.offset(x_off, y_off, child)
    return OffsetContainer:new{x_off = x_off, y_off = y_off, child}
end

-- ---------- 可点击容器 ----------
-- 两种构造方式都支持（原来分成两派，各自只认一种）：
--   TapBox:new{dimen = Geom:new{w, h}}                  -- 尺寸已知，子控件自己摆
--   TapBox:new{width = w, height = h, widget = child}   -- 子控件居中放进盒子
--
-- 选项：
--   enabled      false 时吞掉点击不触发（原来只有工具栏那版支持）
--   hold_callback 有值才注册长按/长按释放，避免无长按的卡片抢事件
--   debounce     秒；>0 时该容器在窗口期内只认第一次 tap（首页防连点开书）
-- 0.7.13：跨控件「同一帧两下」去重（点击穿透）。
-- 真机现象（12-14 22:51:41，日志同一秒出现 more_row 与 open_book）：设备卡顿时点击会排队，
-- 恢复后积压的几下在几毫秒内一起派发——点「更多」打开面板的那一下，同时命中了面板下面的
-- 书架卡片，于是「点菜单却进了书」。这里做最小护栏：0.15s 内第二个**位置不同**的 TapBox
-- 不再触发。同控件的双击仍由各自的 debounce 管；正常连点两本不同的书也远超这个窗口。
-- 0.7.18（P2）：去重收窄到「同一输入帧」——同一批 InputEvent 里积压的多下才会互吞，
-- 快设备/自动化里两次独立点击（各自一帧）不再被误吞。被吞时升到 warn 级并带 xread
-- 前缀，诊断日志里能直接 grep 到（原来只有 dbg，用户日志永远看不到）。
local LAST_TAP = { at = 0, x = -1, y = -1, frame = -1 }
local CROSS_TAP_WINDOW = 0.15

--- 吞掉这一下并留痕（只记日志，不弹窗）：便于下一次真机日志直接确认是不是穿透。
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
    -- 把实际绘制位置写回 dimen：GestureRange 持有的是这张表的引用，
    -- 这样命中区会自动跟着布局走，不用每处再手动同步一次。
    self.dimen.x, self.dimen.y = x, y
    if self[1] then self[1]:paintTo(bb, x, y) end
end

function TapBox:onTapSelect(_, ges)
    if self._hold_handled then
        self._hold_handled = false
        return true
    end
    if self.enabled == false then return true end
    -- 用墙上时钟做双击防抖（os.clock 是 CPU 时间，UI 卡住时几乎不走，
    -- 会把之后几十秒的点击全部误判成「防抖期」吞掉）
    local now = U.now()
    local gx = tonumber(ges and ges.pos and ges.pos.x) or tonumber(self.dimen.x) or 0
    local gy = tonumber(ges and ges.pos and ges.pos.y) or tonumber(self.dimen.y) or 0
    -- 0.7.13：卡顿后积压的点击会被成串派发，一次手势可能打中两个控件。
    -- 第二个（位置不同、且在 0.15s 内）直接吞掉，避免「点菜单却进了书」。
    if cross_tap_blocked(gx, gy, now) then
        -- 在吞用户输入，警告级留痕（grep tap_cross）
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
    self.hold_callback(self.dimen:copy())
    return true
end

function TapBox:onHoldReleaseSelect()
    if not self._hold_handled then return false end
    self._hold_handled = false
    local window = tonumber(self.debounce) or 0
    if window > 0 then self._tap_block_until = U.now() + window end
    return true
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

-- ---------- 圆角封面 ----------
-- 在图片本身的外接矩形上只削掉四个角，而不是套一圈带 padding 的圆角框：
-- 封面能和格子完全对齐。ink_boost 用 darkenRect 轻微提对比，让浅色封面
-- 在墨水屏上不至于发灰（深色封面靠 clamp 上限控制，不会糊成黑块）。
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

-- ---------- 封面图 ----------
-- 首页「最近阅读」卡片和满屏书架的格子封面原来各有一份 image_widget，
-- 两边的圆角/墨色/缓存策略只能靠注释对齐（书架那份注释就写着「统一成首页那张」）。
-- 0.6.279：合成这一个实现，参数只有一个 ink_boost（封面提对比强度）。
-- @param opts.ink_boost 墨色提亮强度，默认 .08
-- @param opts.perf 若给了字符串，按这个标签记账「造图耗时」（书架在用）
-- @return 圆角封面控件；path 为空或图坏了返回 nil
function M.cover(path, width, height, opts)
    opts = opts or {}
    path = tostring(path or "")
    if path == "" then return nil end
    local Perf
    local t0
    if opts.perf then
        Perf = require("xread.core.perf")
        t0 = Perf.now_ms()
    end
    local image
    local ok = Safe.safe(function()
        image = ImageWidget:new{
            file = path,
            width = width,
            height = height,
            -- 一律拉伸铺满：等比 best-fit 会在上下留白条，封面看着像被缩了一圈。
            use_legacy_image_scaling = false,
            -- 低内存设备不进全局 ImageCache：缓存里每张封面都是常驻 Blitbuffer，
            -- 首页+书架+翻过的页会一直堆着；交给 widget 自己持有，widget 树 free() 时回收。
            file_do_cache = Memory.cover_do_cache(),
        }
        image:getSize()
    end)
    if not ok or not image then
        if image and type(image.free) == "function" then Safe.safe(image.free, image) end
        if Perf then Perf.add(opts.perf, Perf.now_ms() - t0, "failed") end
        return nil
    end
    if Perf then Perf.add(opts.perf, Perf.now_ms() - t0, "ok") end
    return M.rounded_image(width, height, Tokens.rd("md", 5, 13),
        tonumber(opts.ink_boost) or .08,
        CenterContainer:new{dimen = Geom:new{w = width, h = height}, image})
end

-- ---------- 定尺白框 ----------
-- 尺寸写死的 FrameContainer：宽度不受内容影响，内容居中。
-- options: bordersize / padding / margin / radius / background / color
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

-- ---------- 三态按钮 ----------
-- 0.6.201：按下 / 禁用 / 加载三态从「只有数据层」落到真实控件。
-- 以前的 text_button 只有白底 + 回调，页码到头（callback=nil）看起来仍是可点的；
-- 加载态也没有任何反馈。这里用 tokens + states 直接画，三态可区分。
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")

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
    local ok_t, Tokens = Safe.probe(require, "xread.xreadui.tokens")
    local ok_s, States = Safe.probe(require, "xread.xreadui.states")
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
    UIManager:setDirty(self, "ui")
    Timer.fire("ui", 0.10, function()
        self._pressed = false
        UIManager:setDirty(self, "ui")
        if self.callback then self.callback(self.dimen:copy()) end
    end)
    return true
end

--- opts: kind / state / mode / face / bordersize / radius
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
