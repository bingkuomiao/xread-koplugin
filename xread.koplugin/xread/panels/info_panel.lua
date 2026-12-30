-- xread.koplugin/xread/panels/info_panel.lua
-- 0.6.284：只读信息卡组件（关于本机这类「分组 + 标签/取值」面板共用）。
--
-- 背景：`menus/update.lua` 的「关于本机」自己拼了一遍 PanelMetrics + MenuBuilder
-- 分组标题 + 卡片 + 提示段，再自己算 edge 宽度、自己重开面板；其中「后端版本」
-- 那一行还得把 ParamRow 的 value_widget 抓出来存到 XRead 上，异步拿到版本号后
-- 再手工 setText + setDirty。第二处要展示只读信息（设备信息 / 诊断摘要）时，
-- 这套代码就得再抄一遍。这里收成一份：
--
--   声明「几组、每组几行」，取值行带 key 就能事后改字，刷新由组件自己负责。
--
-- 版式（pad / row_h / 五档字号 / 贴边与居中宽度）与 0.6.280 的关于面板逐像素
-- 一致：PanelMetrics 出度量、MenuBuilder 出行与卡片外壳，本组件只做组装。
--
-- 不碰业务：什么时候取数据、取不到显示什么，都由调用方决定。
local Err = require("xread.core.err")
local Screen = require("device").screen
local Blitbuffer = require("ffi/blitbuffer")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local TextBoxWidget = require("ui/widget/textboxwidget")
local MenuBuilder = require("xread.panels.menu_builder")
local PanelMetrics = require("xread.panels.panel_metrics")
local Repaint = require("xread.uikit.repaint")
local M = {}
local InfoPanel = {}
InfoPanel.__index = InfoPanel
--- 新建一份只读信息面板描述（此时还没建 widget）。
-- @param spec.title   面板标题
-- @param spec.groups  { { title = "分组名"(可空), rows = { row, ... } }, ... }
--   row 字段：label（左标签，必填）、value（右取值）、key（可选，事后改字用）、
--            arrow（true = 右侧带 ›）、on_tap（整行可点）、value_bold
-- @param spec.hints   底部署名式灰色小字（字符串数组，可选）
-- @param spec.edge    true = 顶部贴边整宽（从「更多」页进入）；默认居中
-- @param spec.width   覆盖面板宽度（可选）
-- @param spec.on_close 关闭回调（点 ✕ / 点空白 / 返回键都会走）
function M.new(spec)
    local o = setmetatable({
        spec = spec or {},
        rows = {},      -- key -> ParamRow（取值行句柄）
        dialog = nil,
    }, InfoPanel)
    return o
end
--- 按屏宽算面板宽度：贴边取整宽，居中限 700。
local function panel_width(spec)
    if spec.width then return spec.width end
    local sw = Screen:getWidth()
    if spec.edge == true then return sw end
    -- 0.6.291：原来限宽 700，在 1072 屏上只占 65%，标签与右侧取值被拉得很开。
    -- 放到 860（约 80% 屏宽），左右各留 60 的呼吸位。
    return math.min(sw - Screen:scaleBySize(60), 860)
end
--- 建面板并显示，返回 dialog（同时挂在 self.dialog 上）。
function InfoPanel:show()
    local spec = self.spec
    local sh = Screen:getHeight()
    local W = panel_width(spec)
    local PM = PanelMetrics.new{ W = W, sh = sh }
    local MB = MenuBuilder.new{
        inner_w = PM.inner_w, content_w = PM.content_w, hpad = PM.hpad, row_h = PM.row_h,
        faces = { group = PM.face_group, row = PM.face_row, value = PM.face_value },
        title = { color = Blitbuffer.COLOR_GRAY_5, gap_top = Screen:scaleBySize(14) },
    }
    local rows = VerticalGroup:new{ align = "left" }
    local dialog -- forward：行按压反馈需要按所在面板区域局部刷新
    local row_count = 0
    for _i, group in ipairs(spec.groups or {}) do
        if group.title and group.title ~= "" then
            rows[#rows + 1] = MB.group_title(group.title)
        else
            -- 0.7.71：无分组标题时补一小段标题与卡片间的呼吸位，避免分割线贴着卡片顶边。
            rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(12) }
        end
        local card_rows = {}
        for _j, r in ipairs(group.rows or {}) do
            local w = MB.row(r.label, r.value, r.on_tap, {
                arrow = r.arrow, value_face = r.value_face, value_bold = r.value_bold,
                on_dirty = function(row)
                    if dialog then Repaint.setDirty(dialog, Repaint.panel_mode(), Repaint.region_of(row)) end
                end,
            })
            if r.key then self.rows[r.key] = w end
            card_rows[#card_rows + 1] = w
            row_count = row_count + 1
        end
        rows[#rows + 1] = MB.card(card_rows)
    end
    local hints = spec.hints or {}
    if #hints > 0 then
        rows[#rows + 1] = VerticalSpan:new{ width = Screen:scaleBySize(12) }
        for _i, hint in ipairs(hints) do
            rows[#rows + 1] = TextBoxWidget:new{
                text = hint, face = PM.face_hint, fgcolor = Blitbuffer.COLOR_GRAY_6,
                width = PM.inner_w, alignment = "left",
            }
        end
    end
    local on_close = spec.on_close
    -- 0.7.79：关闭方式统一到 FormPanel（地址管理/账号管理）那套——业务层自己
    -- 关闭面板，InfoPanel 组件层不再兜底。为此把 dialog 作为参数传给业务回调
    -- on_close(dialog)，业务不必捕获 dialog 引用，从根本上规避 0.7.74 那套
    -- 「闭包捕获 nil」的坑。
    -- 三条关闭路径都保留：点 ✕ 走 CloseButton 的 callback（即本回调）；点空白/返回键
    -- 走 Modal 的 request_close（其内部有 still_shown 兜底）；两条路径都经过业务
    -- on_close 自关。caller 必须传 on_close（「关于本机」「我的网络」都在 spec 里传）。
    dialog = MB.card_panel{
        title = spec.title, rows = rows,
        inner_w = PM.inner_w, pad = PM.pad, sh = sh, W = W,
        face_title = PM.face_title, edge = spec.edge == true,
        gap_top = PM.pad,
        gap_bottom = 0,
        on_close = function()
            self.dialog = nil
            if on_close then on_close(dialog) end
        end,
    }
    self.dialog = dialog
    -- 用例钩子（只读）：面板类型、行数、标题
    dialog.info_panel = true
    dialog.info_row_count = row_count
    dialog.panel_title = spec.title
    return dialog
end
--- 取某个取值行的 widget（需要自己 setText 的场合用；一般用 set_value）。
function InfoPanel:row(key)
    return self.rows[key]
end
--- 就地改某个取值行的文字。成功返回 true。
-- 面板已关闭 / key 不存在 / 行已销毁时返回 false，调用方不必再判空。
function InfoPanel:set_value(key, text)
    local w = self.rows[key]
    if not w or not w.value_widget or w._miu_closed then return false, false end
    local next_text = tostring(text or "")
    local vw = w.value_widget
    local prev = nil
    if type(vw.getText) == "function" then
        local ok, t = Err.safe("ui", "info_panel.getText", nil, function() return vw:getText() end)
        if ok then prev = t end
    end
    if prev == nil then prev = vw.text end
    if prev ~= nil and tostring(prev) == next_text then
        return true, false
    end
    vw:setText(next_text)
    return true, true
end
--- 改字后局部刷一次：只刷面板 frame 区域、用面板清底模式（不整屏 ui 连闪，
--- 又能在 e-ink 上清掉旧字残影）。
function InfoPanel:repaint()
    local d = self.dialog
    if not d or d._miu_closed then return end
    local rect = d._xread_panel_rect
    -- 面板 alpha=0.5 会让 UIManager 重画底层缓冲，但 refreshregion 只覆盖面板，
    -- 物理刷新仅限这一块；面板外不会跟着闪，e-ink 用 [partial] 清残影。
    Repaint.setDirty(d, Repaint.panel_mode(), rect)
end
--- 只刷新某个取值行（异步回填版本号用）：不重绘整个面板。
function InfoPanel:repaint_row(key)
    local d = self.dialog
    if not d or d._miu_closed then return end
    local w = self.rows[key]
    local rect = w and Repaint.region_of(w) or nil
    Repaint.setDirty(d, Repaint.panel_mode(), rect or d._xread_panel_rect)
end
--- 关闭面板（幂等）。
function InfoPanel:close()
    local d = self.dialog
    self.dialog = nil
    if d then Repaint.close(d) end
end
return M
