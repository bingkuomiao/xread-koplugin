local Safe = require("xread.core.err").scope("morepanel")
local Perf = require("xread.core.perf")
local logger = require("logger")
local Repaint = require("xread.uikit.repaint")
local UIManager = require("ui/uimanager")
local Screen = require("device").screen
local Autotest = require("xread.core.autotest")
local UICommon = require("xread.uikit.ui_common")
local IconRegistry = require("xread.uikit.icon_registry")
local MenuBuilder = require("xread.panels.menu_builder")
local _ = require("gettext")
local M = {}
-- 若面板被 Page/ReaderUI 切换或系统回收静默关掉、却没走 dismiss()，引用仍在、
-- 面板其实已不在屏，此时旧去重逻辑会一直「复用」而不新建，表现为点更多完全没反应。
local function panel_alive(w)
    if not w or w._miu_closed then return false end
    local ok, shown = Safe.probe(function() return UIManager:isWidgetShown(w) end)
    if ok and shown ~= nil then return shown == true end
    local stack = UIManager._window_stack or {}
    for i = #stack, 1, -1 do
        if stack[i] and stack[i].widget == w then return true end
    end
    return false
end
M.panel_alive = panel_alive
function M.setup(env)
    local XRead = env.XRead
    local SHARED = env.SHARED
    local api = SHARED.services.menu_entries or {}; SHARED.services.menu_entries = api
-- ---------- 更多面板（首页 ≡ / 设置入口） ----------
-- 通用：标题 + 一列功能行 + 点空白/返回键关闭的全屏浮层
function api.showMoreListPanel(self, title, items, opts)
    Perf.begin("panel_build")
    -- 连点/卡顿排队时会连续调到这里：先把上一个关掉，避免两层完全重叠的面板。
    -- 引用必须放 SHARED：FM 和 ReaderUI 各有一个插件实例（各自一份 self），
    -- 用 self._more_panel_view 时两个实例互相看不见对方弹的面板，叠两层后
    -- 点哪一行都只是关掉最上面那层、露出下面一模一样的一层，看起来「完全没反应」。
    local prev = SHARED.runtime:get("more_panel") or self._more_panel_view
    -- 先按 UIManager 真实窗口栈确认 survived，失效引用立刻清掉再正常新建。
    if prev and not panel_alive(prev) then
        if SHARED.runtime:get("more_panel") == prev then SHARED.runtime:set("more_panel", nil)end
        if self._more_panel_view == prev then self._more_panel_view = nil end
        SHARED.runtime:set("more_panel_sig", nil)
        prev = nil
    end
    local sig = tostring(title) .. "|" .. tostring(opts and opts.hint or "")
    for _, it in ipairs(items or {}) do
        sig = sig .. "|" .. tostring(it.label) .. "=" .. tostring(it.key or "")
    end
    if prev and SHARED.runtime:get("more_panel_sig") == sig then
        if Autotest.enabled() then Autotest.log("more_panel_reuse") end
        Perf.finish("panel_build", "reused")
        return
    end
    if prev then
        Safe.safe(function() UIManager:close(prev) end)
        if Autotest.enabled() then Autotest.log("more_panel_reuse") end
    end
    SHARED.runtime:set("more_panel_sig", sig)
    SHARED.runtime:set("more_panel", nil); self._more_panel_view = nil
    local VerticalGroup = require("ui/widget/verticalgroup")
    local HorizontalGroup = require("ui/widget/horizontalgroup")
    local HorizontalSpan = require("ui/widget/horizontalspan")
    local FrameContainer = require("ui/widget/container/framecontainer")
    local CenterContainer = require("ui/widget/container/centercontainer")
    local LeftContainer = require("ui/widget/container/leftcontainer")
    local InputContainer = require("ui/widget/container/inputcontainer")
    local TextBoxWidget = require("ui/widget/textboxwidget")
    local TextWidget = require("ui/widget/textwidget")
    local VerticalSpan = require("ui/widget/verticalspan")
    local GestureRange = require("ui/gesturerange")
    local Font = require("ui/font")
    local Blitbuffer = require("ffi/blitbuffer")
    local Geom = require("ui/geometry")
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    -- 全宽、贴边、无外框的白色面板。
    local half = opts and opts.half_screen == true
    local edge = opts and opts.edge_panel == true
    local flush = half or edge
    local hide_title = opts and opts.hide_title == true
    local edge_margin = flush and 0 or Screen:scaleBySize(12)
    local W = flush and sw or math.min(sw - 80, 700)
    local pad = flush and (half and 0 or Screen:scaleBySize(18)) or math.floor(sw * 0.03)
    local inner_w = W - pad * 2
    local face_title = Font:getFace("cfont", 24)
    local face_row = Font:getFace("cfont", 21)
    local face_row_small = Font:getFace("cfont", 15)
    local face_hint = Font:getFace("smallinfofont", 14)
    local dialog  -- forward
    local press_lock = false
    -- 统一关闭路径（✕ / 点空白 / 返回键 / 行点击）：清引用 + full 刷。
    -- 收敛到一处，既避免 four-copy 漂移，也保证 autotest 的 more_panel_reuse 语义。
    local function dismiss(defer)
        if self._more_panel_view == dialog then self._more_panel_view = nil end
        if SHARED.runtime:get("more_panel") == dialog then SHARED.runtime:set("more_panel", nil)end
        SHARED.runtime:set("more_panel_sig", nil)
        if defer then
            Repaint.close(dialog, "defer")
        else
            Repaint.close(dialog)   -- 0.6.132：关闭即整屏 full，无 partial 过渡帧
        end
    end
    local MoreRow = InputContainer:extend{
        text = nil, width = nil, height = nil, callback = nil, face = nil,
        icon = nil, chevron = false, inset_style = false,
    }
    function MoreRow:init()
        self._pressed = false
        local hpad = Screen:scaleBySize(14)
        local icon_size = Screen:scaleBySize(24)
        local icon_w = self.icon and Screen:scaleBySize(30) or 0
        local icon_gap = self.icon and Screen:scaleBySize(12) or 0
        local chevron_size = Screen:scaleBySize(18)
        local chevron_w = self.chevron and Screen:scaleBySize(24) or 0
        local chevron_gap = self.chevron and Screen:scaleBySize(8) or 0
        local text_w = math.max(1, self.width - hpad * 2 - icon_w - icon_gap
            - chevron_w - chevron_gap)
        local tw = TextWidget:new{
            text = self.text,
            face = self.face or face_row,
            bold = true,
            fgcolor = Blitbuffer.COLOR_BLACK,
            max_width = text_w,
        }
        local parts = HorizontalGroup:new{ align = "center" }
        if self.icon then
            local icon_widget = IconRegistry.widget(self.icon, icon_size)
            self.icon_widget = icon_widget
            parts[#parts + 1] = CenterContainer:new{
                dimen = Geom:new{ w = icon_w, h = self.height }, icon_widget,
            }
            parts[#parts + 1] = HorizontalSpan:new{ width = icon_gap }
        end
        parts[#parts + 1] = LeftContainer:new{
            dimen = Geom:new{ w = text_w, h = self.height }, tw,
        }
        if self.chevron then
            parts[#parts + 1] = HorizontalSpan:new{ width = chevron_gap }
            local chevron_widget = IconRegistry.widget("chevron-right", chevron_size)
            self.chevron_widget = chevron_widget
            parts[#parts + 1] = CenterContainer:new{
                dimen = Geom:new{ w = chevron_w, h = self.height },
                chevron_widget,
            }
        end
        self.frame = FrameContainer:new{
            bordersize = self.inset_style and 0 or 1, color = Blitbuffer.COLOR_GRAY_D,
            background = Blitbuffer.COLOR_WHITE,
            padding = 0, margin = 0,
            padding_left = hpad, padding_right = hpad,
            width = self.width, height = self.height,
            parts,
        }
        self[1] = self.frame
        self.text_widget = tw   -- 供异步结果就地改文字（如后端版本）
        self.dimen = Geom:new{ w = self.width, h = self.height }
        self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = self.dimen } } }
    end
    function MoreRow:setPressed(pressed)
        pressed = pressed == true
        if self._pressed == pressed then return end
        self._pressed = pressed
        local fg = pressed and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK
        if self.text_widget then self.text_widget.fgcolor = fg end
        for _, w in ipairs({ self.icon_widget, self.chevron_widget }) do
            if w then
                if w.fgcolor ~= nil then w.fgcolor = fg end
                if w.invert ~= nil or w.file ~= nil or w._bb ~= nil then w.invert = pressed end
            end
        end
        if self.frame then
            self.frame.background = pressed and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE
        end
        if Repaint and type(Repaint.setDirty) == "function" then
            local mode = type(Repaint.panel_mode) == "function" and Repaint.panel_mode() or "ui"
            local region = type(Repaint.region_of) == "function" and Repaint.region_of(self) or nil
            Repaint.setDirty(dialog or "all", mode, region)
        end
        -- 按下态必须立刻上屏：只 setDirty 时后续关闭/新面板刷新会在同一轮
        -- 事件循环里合并覆盖，真机上几乎看不到整行黑底白字。
        if pressed and type(UIManager.forceRePaint) == "function" then
            Safe.safe(function() UIManager:forceRePaint() end)
        end
    end
    function MoreRow:onTap()
        if not self.callback or self._pressed or press_lock then return true end
        press_lock = true
        self:setPressed(true)
        local callback = self.callback
        local function finish()
            if dialog and not panel_alive(dialog) then return end
            callback()
        end
        if Repaint and type(Repaint.debounce) == "function" then
            Repaint.debounce("more_row_press." .. tostring(self), 0.12, finish)
        else
            finish()
        end
        return true
    end
    -- 自动验收：打印每行的屏幕中心坐标，用例按「文字 → 坐标」点击。
    -- 原来 15c/29 是硬编码 y（495/596/…/1000），一加菜单项就全部点偏，
    -- 只能靠人去数行数改坐标。这里让面板自己报位置，增删条目不用再动用例。
    function MoreRow:paintTo(bb, x, y)
        self._screen_rect = Geom:new{ x = math.floor(x), y = math.floor(y),
            w = self.width, h = self.height }
        if not self._pos_logged and Autotest.enabled() then
            self._pos_logged = true
            Autotest.logf("more_row text=%s x=%d y=%d w=%d h=%d",
                tostring(self.text or ""),
                math.floor(x + self.width / 2), math.floor(y + self.height / 2),
                self.width, self.height)
        end
        return InputContainer.paintTo(self, bb, x, y)
    end
    -- 压到 56/6，五项连分隔线约 380px，一屏能放下全部条目。
    local row_h = flush and Screen:scaleBySize(56) or Screen:scaleBySize(44)
    local gap = flush and Screen:scaleBySize(6) or Screen:scaleBySize(8)
    local close_h = flush and UICommon.closeButtonSize() or 0
    local hint_h = (flush and opts and opts.hint) and Screen:scaleBySize(44) or 0
    local panel_h
    if flush then
        local title_gap = Screen:scaleBySize(14)
        local bottom_gap = Screen:scaleBySize(14)
        local rows_h = #items * row_h + gap * math.max(0, #items - 1)
        panel_h = pad * 2 + close_h + title_gap * 2 + 1 + rows_h + hint_h + bottom_gap
        panel_h = math.min(sh, panel_h)
    end
    local rows = VerticalGroup:new{ align = "left" }
    local rows_map = {}
    -- 第一条插件管理上方仍保留一条贯通左右边缘的分隔线。
    local inset_rows = half
    local row_inset = Screen:scaleBySize(14)
    for idx, item in ipairs(items) do
        local row = MoreRow:new{
            text = item.label,
            width = inner_w, height = row_h,
            face = item.small and face_row_small or nil,
            icon = item.icon,
            chevron = item.chevron == true,
            inset_style = inset_rows,
            callback = function()
                -- callback 为空的行是纯信息展示（如版本号），点击无动作
                if item.callback then
                    -- dismiss 统一做「关面板 + 清引用 + 整屏重绘」：这个面板是整屏的
                    -- （居中卡片 + 压暗遮罩），不整屏重绘底下会留旧卡片/底图残影
                    -- （「系统管理」打开 KOReader 菜单时最明显）。
                    -- 下一 tick 打开的新界面（Modal.show / MessageBox / KOReader 菜单都会
                    -- 实测间隔 52ms，真机上连闪两下；改成 defer 后只闪一次。
                    -- 若该行动作压根不刷屏（纯后台任务），0.25s 后 watchdog 自己解冻，
                    -- 仍然是 1 次 full，只是晚一点点 —— 不会出现「面板关不掉」。
                    dismiss("defer")
                    -- 动作挪到下一 tick：同一帧里「关面板 + 开菜单」在卡顿（事件排队）
                    -- 时会被这次整屏重绘盖掉，屏幕上看不出任何变化（用户报的
                    -- 「点系统管理没反应」）。分开两个 tick，菜单一定画在面板之后。
                    local act = item.callback
                    if Autotest.enabled() then
                        Autotest.logf("more_row_tap tag=%s", tostring(item.key or item.label or ""))
                    end
                    SHARED.services.lifecycle.next_tick(function()
                        local ok, err = Safe.safe(act)
                        if not ok then
                            logger.warn("xread more_row action failed:", err)
                        end
                    end, SHARED.services.lifecycle.app())
                end
                return true
            end,
        }
        rows[#rows + 1] = row
        if item.key then rows_map[item.key] = row end
        if inset_rows then
            if idx < #items then
                rows[#rows + 1] = MenuBuilder.divider(inner_w, row_inset, row_inset)
                rows[#rows + 1] = HorizontalSpan:new{ width = gap }
            end
        elseif idx < #items then
            rows[#rows + 1] = HorizontalSpan:new{ width = gap }
        end
    end
    local card = VerticalGroup:new{ align = "left" }
    local close_w = UICommon.closeButtonSize()
    if hide_title then
        local stretch = inner_w - close_w
        if stretch < 0 then stretch = 0 end
        card[#card + 1] = HorizontalGroup:new{ align = "center",
            HorizontalSpan:new{ width = stretch },
            UICommon.closeButtonAtEdge(dismiss, 0, close_w) }
    else
        -- 更多设置按用户要求去掉标题下分割线；标题行上下留白对称，视觉垂直居中。
        -- 关闭按钮在无外壳 padding 的贴边页里额外留 18，和加载管理等页面同距。
        local header_pad = flush and Screen:scaleBySize(18) or 0
        local title_left = flush and Screen:scaleBySize(18) or 0
        card[#card + 1] = MenuBuilder.panel_header{
            title = title, inner_w = inner_w, pad = pad,
            face_title = face_title, on_close = dismiss,
            title_left = title_left,
            close_reserve = flush and 0 or nil,
            close_edge = flush and 0 or nil,
            right_margin = header_pad,
            top_pad = header_pad,
            divider = not inset_rows,
            gap_top = header_pad,
            gap_bottom = header_pad,
        }
        if inset_rows then
            card[#card + 1] = MenuBuilder.divider(inner_w, 0, 0)
        end
    end
    card[#card + 1] = rows
    if inset_rows then
        card[#card + 1] = VerticalSpan:new{ width = Screen:scaleBySize(14) }
    end
    if opts and opts.hint then
        card[#card + 1] = HorizontalSpan:new{ width = Screen:scaleBySize(14) }
        card[#card + 1] = TextBoxWidget:new{
            text = opts.hint, face = face_hint,
            width = inner_w, fgcolor = Blitbuffer.COLOR_GRAY_6,
        }
    end
    local ok_card_size, card_size = Safe.safe(function() return card:getSize() end)
    if flush and ok_card_size and card_size then
        panel_h = math.min(sh, card_size.h + pad * 2 + 2)
    end
    local frame = FrameContainer:new{
        bordersize = flush and 0 or 2, color = Blitbuffer.COLOR_BLACK,
        background = Blitbuffer.COLOR_WHITE, radius = flush and 0 or 8,
        padding = pad, margin = 0,
        card,
    }
    if flush then
        -- FrameContainer 的 paintTo 支持 width/height，但 getSize 仍按内容算。
        -- 这里固定外壳尺寸并覆盖 getSize，Modal 才能按「半屏高度」定位；
        -- 内容仍从顶部开始排，底部留白作为面板的呼吸区。
        frame.width, frame.height = W, panel_h
        local base_get_size = FrameContainer.getSize
        frame.getSize = function(self)
            -- 先跑原实现，让它算好 _padding_left/_padding_right 等绘制缓存。
            base_get_size(self)
            return Geom:new{ w = W, h = panel_h }
        end
    end
    -- 点空白或按返回键直接关闭（无草稿要保存）。外壳统一走 Modal 工厂：
    -- 单实例互斥 + show 前整屏基线刷（修正文重影）+ 半透明遮罩，都在工厂里。
    local Modal = require("xread.uikit.modal")
    local align = flush and "top" or (opts and opts.align or nil)
    dialog = Modal.show{
        frame = frame,
        show_mode = flush and Repaint.soft_panel_mode and Repaint.soft_panel_mode() or nil,
        on_close = dismiss,
        align = align,
        margin = edge_margin,
        channel = opts and opts.channel or nil,
        replace = opts and opts.replace,
        -- 0.8.98：白天也取消贴边「更多」的全屏压暗（居中弹窗仍压暗），
        -- 只重绘面板区域，刷新面积约减半；夜间仍由 Modal 走夜间高保真局刷。
        dim_backdrop = not flush,
        -- 面板下边沿补一条整宽黑色边线（与 KOReader 原生系统管理菜单一致）。
        bottom_rule = flush,
    }
    dialog._owner = self
    self._more_panel_view = dialog
    SHARED.runtime:set("more_panel", dialog)
    Perf.finish("panel_build", "rows=" .. tostring(#items))
    if opts and type(opts.on_rows_built) == "function" then
        Safe.safe(opts.on_rows_built, rows_map)
    end
    return dialog
end
end
return M
