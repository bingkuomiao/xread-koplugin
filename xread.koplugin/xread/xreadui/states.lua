-- xread.koplugin/xread/xreadui/states.lua
-- 交互态（0.6.200，美观整改第一批）。
--
-- 问题：按钮只有「正常」一种画法，按下没有反馈、禁用和正常一样显眼；
-- 列表选中只靠字色，加载态各模块自己写「加载中…」。
--
-- 这里把四态收敛成纯数据：normal / pressed / selected / disabled / loading。
-- 渲染层只取 state_style(kind, state) 的 bg/fg/line，不再各写一套判断。

local Tokens = require("xread.xreadui.tokens")

local M = {}

M.states = { normal = true, pressed = true, selected = true, disabled = true, loading = true }

--- 按钮/行的四态样式。
--- @param kind "primary" | "secondary" | "ghost" | "danger" | "row"
--- @param state "normal" | "pressed" | "selected" | "disabled" | "loading"
function M.style(kind, state, mode)
    kind = kind or "secondary"
    state = M.states[state] and state or "normal"
    local T = Tokens

    local bg_role, fg_role, line_role = "surface", "text", "line"
    if kind == "primary" then
        bg_role, fg_role = "accent", "on_accent"
    elseif kind == "danger" then
        bg_role, fg_role = "danger", "on_accent"
    elseif kind == "ghost" then
        bg_role, fg_role = nil, "text"
    elseif kind == "row" then
        bg_role, fg_role = nil, "text"
    end

    if state == "pressed" then
        bg_role = bg_role and "pressed" or nil
        if not bg_role then bg_role = "pressed" end
    elseif state == "selected" then
        if kind == "row" or kind == "ghost" then
            bg_role, fg_role = "surface_alt", "text"
        else
            bg_role, fg_role = "accent", "on_accent"
        end
    elseif state == "disabled" then
        -- ghost 是「无底色」按钮（分页条 ‹ › 等）：禁用时只淡化前景，
        -- 不能补 surface_alt 底色，否则首页/书架左下角会多出一块浅灰方块。
        if kind ~= "ghost" then bg_role = bg_role or "surface_alt" end
        fg_role = "disabled"
        line_role = "disabled"
    elseif state == "loading" then
        fg_role = "text_dim"
    end

    return {
        state = state,
        bg = bg_role and T.color(bg_role, mode) or nil,
        fg = T.color(fg_role, mode),
        line = T.color(line_role, mode),
        dim = (state == "disabled"),
        interactive = (state ~= "disabled" and state ~= "loading"),
    }
end

--- 加载指示：纯 ASCII，不依赖字体里有没有 Braille/几何字符。
M.SPINNER = { "|", "/", "-", "\\" }

function M.spinner(frame)
    local i = (math.floor(tonumber(frame) or 0) % #M.SPINNER) + 1
    return M.SPINNER[i]
end

--- 列表行状态优先级：disabled > selected > pressed > normal。
--- 调用方只需传布尔标记，避免多处各写一套 if。
function M.row_state(opts)
    opts = opts or {}
    if opts.disabled then return "disabled" end
    if opts.selected then return "selected" end
    if opts.pressed then return "pressed" end
    if opts.loading then return "loading" end
    return "normal"
end

function M.describe()
    local s = M.style("primary", "pressed")
    return string.format("states=%d spinner=%s pressed_bg=%s",
        #M.SPINNER, M.spinner(0), tostring(s.bg))
end

return M
