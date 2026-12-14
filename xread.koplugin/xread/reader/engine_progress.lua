-- xread.koplugin/xread/reader/engine_progress.lua
-- 「开书 / 换章」引擎加载进度条的重定位。
--
-- 背景：这条进度条不是插件画的，而是 KOReader 核心的
-- ReaderRolling:showEngineProgress()（apps/reader/modules/readerrolling.lua）：
--   · 位置固定 (0, Size.margin.small) —— 屏幕左上角；
--   · 宽度 1/3 屏、纯黑填充，直接 paintTo(Screen.bb) + Screen:refreshFast；
--   · 加载/渲染超过 2 秒才出现，之后每 500ms 刷一次。
-- 开书慢的时候（例如某本书首次只有一章正文、要等后端与 crengine 解析），
-- 它就长时间挂在「首页」左上角，看起来像界面残影或渲染故障 —— 用户报的现象。
--
-- 本模块把这条 bar 从左上角搬到屏幕中部（默认），也可以整体隐藏：
--   · mode = "center"：居中的「正在打开…」+ 进度条（白底，深色填充）；
--   · mode = "hide"  ：完全不画（适合完全不要任何加载提示的场景）；
--   · mode = "native"：保留核心原样（左上角），用于对照/回退。
-- 只在 direct-paint 阶段生效：加载完成（percent == nil）后不补刷，
-- 与核心一致，交给随后阅读器的整屏刷新覆盖，避免额外闪一次。
--
-- 说明：沿用核心的「首次延迟 + 500ms 节流」。0.6.196 起首次延迟按屏幕分档：
-- 非 e-ink 0.3s（点了就有反馈，快开不会闪），e-ink 仍 2s（避免整屏刷新闪动）。
-- 只改变出现时机与落点，不改核心的绘制逻辑。XREAD_OPEN_PROGRESS_INITIAL / _UPDATE 仅自动验收使用。

local Safe = require("xread.core.err").scope("engineprogress")
local Blitbuffer = require("ffi/blitbuffer")
local Screen = require("device").screen
local Size = require("ui/size")
local Font = require("ui/font")
local ProgressWidget = require("ui/widget/progresswidget")
local TextWidget = require("ui/widget/textwidget")
local logger = require("logger")
local _ = require("gettext")

local M = {}

-- 与核心相同的两个时间常数；自动验收可用环境变量压到 0。
M.initial_delay = 2
M.update_delay = .5

local INSTALLED = false
local ORIGINAL
local mode = "center"    -- center | hide | native

local widget             -- 复用的进度条
local label              -- 复用的「正在打开…」文字
local geom               -- 当前绘制几何 {x, y, w, h, label_h, gap, pad}
local not_before         -- 节流时间点

local function now()
    local ok, socket = Safe.probe(require, "socket")
    if ok and socket and socket.gettime then return socket.gettime() end
    return os.time()
end

local function env_number(name)
    local v = tonumber(os.getenv(name) or "")
    if v and v >= 0 then return v end
end

--- 已绘制的控件与几何全部丢弃（不清屏：交给随后的整屏刷新）
local function reset()
    widget, label, geom = nil, nil, nil
    not_before = nil
end

local function layout()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    if not (sw and sh and sw > 0 and sh > 0) then return nil end
    local w = math.max(Screen:scaleBySize(120), math.floor(sw * .46))
    if w > sw - Screen:scaleBySize(24) then w = sw - Screen:scaleBySize(24) end
    local h = math.max(Size.line.progress or Screen:scaleBySize(6), Screen:scaleBySize(8))
    local gap = Screen:scaleBySize(10)
    local pad = Screen:scaleBySize(12)
    local g = { w = w, h = h, gap = gap, pad = pad, x = math.floor((sw - w) / 2) }
    return g
end

local function build(g)
    -- 进度条：白底 + 1px 黑边 + 纯黑填充。电纸屏要纯黑白，避免灰阶拖影。
    widget = ProgressWidget:new{
        width = g.w,
        height = g.h,
        fillcolor = Blitbuffer.COLOR_BLACK,
        bgcolor = Blitbuffer.COLOR_WHITE,
        bordercolor = Blitbuffer.COLOR_BLACK,
        bordersize = math.max(1, Screen:scaleBySize(1)),
        margin_h = 0,
        margin_v = 0,
        radius = 0,
        percentage = 0,
    }
    label = TextWidget:new{
        text = _("正在打开…"),
        face = Font:getFace("cfont", 20),
        bold = true,
        fgcolor = Blitbuffer.COLOR_BLACK,
    }
    local ok_size, size = Safe.safe(function() return label:getSize() end)
    g.label_w = (ok_size and size and tonumber(size.w)) or 0
    g.label_h = (ok_size and size and tonumber(size.h)) or 0
    -- 整块（文字 + 间距 + 条）水平居中、垂直居中
    local block_h = g.label_h + (g.label_h > 0 and g.gap or 0) + g.h
    g.y = math.max(0, math.floor((Screen:getHeight() - block_h) / 2))
    g.screen_h = Screen:getHeight()
    return g
end

local function paint(percent)
    local g = layout()
    if not g then return end
    -- 尺寸或屏幕高度变了才重建控件（旋转/分辨率切换）
    if not widget or not geom or geom.w ~= g.w or geom.h ~= g.h
        or geom.screen_h ~= g.screen_h then
        geom = build(g)
    end
    if not widget then return end
    widget:setPercentage(percent)
    local block_h = geom.label_h + (geom.label_h > 0 and geom.gap or 0) + geom.h
    local left = geom.x
    local top = geom.y
    local box_x = math.max(0, left - geom.pad)
    local box_y = math.max(0, top - geom.pad)
    local box_w = math.min(Screen:getWidth() - box_x, geom.w + geom.pad * 2)
    local box_h = math.min(Screen:getHeight() - box_y, block_h + geom.pad * 2)
    -- 先铺一块白底：进度条自带白底，但这块白底同时保证「正在打开…」在任何
    -- 底层内容（首页卡片、封面）上都清晰。
    Safe.safe(function() Screen.bb:paintRect(box_x, box_y, box_w, box_h, Blitbuffer.COLOR_WHITE) end)
    if label and geom.label_h > 0 then
        local lx = left + math.floor((geom.w - geom.label_w) / 2)
        if lx < 0 then lx = 0 end
        Safe.safe(function() label:paintTo(Screen.bb, lx, top) end)
    end
    local bar_y = top + geom.label_h + (geom.label_h > 0 and geom.gap or 0)
    widget:paintTo(Screen.bb, left, bar_y)
    -- 直接刷屏：加载期间 UIManager 不会跑，必须自己 refresh。
    -- 优先 fast（纯黑白、开销最小，与核心一致）；老版本没有该接口时逐级退化。
    local refresh = Screen.refreshFast or Screen.refreshPartial or Screen.refreshFull
    if refresh then
        Safe.safe(refresh, Screen, box_x, box_y, box_w, box_h)
    end
end

-- 替换 ReaderRolling.showEngineProgress 的实现（类方法，装一次即对所有
-- 阅读器实例生效：FileManager 侧与 ReaderUI 侧共用同一份 package 缓存）。
local function patched(self, percent)
    if mode == "native" then return ORIGINAL(self, percent) end
    if mode == "hide" then
        reset()
        return
    end
    -- 尊重核心的隐藏开关（cre_show_progress=false）
    local settings = G_reader_settings
    if settings and type(settings.isFalse) == "function" and settings:isFalse("cre_show_progress") then
        reset()
        return
    end
    if percent == nil then
        -- 加载完成：析构，不补刷（随后的整屏刷新会覆盖残余）
        reset()
        return
    end
    local t = now()
    if not_before and t < not_before then return end
    if not not_before then
        -- 与核心一致：超过 initial_delay 仍未加载完才开始显示
        not_before = t + M.initial_delay
        return
    end
    local ok, err = Safe.safe(paint, percent)
    if not ok then
        logger.warn("[XRead][EngineProgress] paint failed", tostring(err))
        reset()
        return
    end
    not_before = t + M.update_delay
end

--- 装补丁（幂等）。真正的「替换 ReaderRolling.showEngineProgress」只在这里做一次。
local function ensure_installed()
    -- 0.6.196：出现阈值按屏幕分档。e-ink 上整屏刷新本身要几百毫秒，
    -- 300ms 就弹进度条会「闪一下」，维持核心的 2s；LCD/桌面下 300ms 已经能感觉到等待，
    -- 提前到 0.3s 更符合「点了就有反馈」，也不会因为快开（<300ms）而闪。
    if not INSTALLED and M.initial_delay == 2 then
        local ok_dev, Device = Safe.probe(require, "device")
        if ok_dev and Device and Device.hasEinkScreen and not Device:hasEinkScreen() then
            M.initial_delay = 0.3
        end
    end
    M.initial_delay = env_number("XREAD_OPEN_PROGRESS_INITIAL") or M.initial_delay
    M.update_delay = env_number("XREAD_OPEN_PROGRESS_UPDATE") or M.update_delay
    if INSTALLED then return true end
    local ok, ReaderRolling = Safe.probe(require, "apps/reader/modules/readerrolling")
    if not ok or type(ReaderRolling) ~= "table"
        or type(ReaderRolling.showEngineProgress) ~= "function" then
        logger.warn("[XRead][EngineProgress] showEngineProgress not found, skip")
        return false
    end
    ORIGINAL = ReaderRolling.showEngineProgress
    ReaderRolling.showEngineProgress = patched
    INSTALLED = true
    logger.info("[XRead][EngineProgress] installed, mode=" .. tostring(mode))
    return true
end

--- 设置显示方式并确保补丁已装（设置面板切换 / 插件启动都走这里）
-- 0.6.273（#1）：这里以前有两份同名 M.set_mode —— 0.6.139 把「居中/隐藏」两态
-- 改成一个「隐藏」开关时重写了一遍，却忘了删上面那份带 install 的实现。Lua 后者
-- 覆盖前者，于是「替换核心 showEngineProgress」这段代码从未执行过：不管选「隐藏」
-- 还是默认居中，核心原生的左上角进度条都照旧画出来，开关等于摆设。
function M.set_mode(next_mode)
    local v = tostring(next_mode or "")
    if v ~= "center" and v ~= "hide" and v ~= "native" then v = "center" end
    if mode ~= v then
        mode = v
        reset()
    end
    return ensure_installed()
end

function M.get_mode()
    return mode
end

--- 是否已接管（验收/诊断用）
function M.installed()
    return INSTALLED
end

--- 当前几何（验收/诊断用；未绘制时为 nil）
function M.debug_geom()
    if not geom then return nil end
    return { x = geom.x, y = geom.y, w = geom.w, h = geom.h,
        label_h = geom.label_h, mode = mode }
end

return M
