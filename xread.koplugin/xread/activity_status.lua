-- 操作状态通道：把「更新中 / 同步中 / 缓存中 / 下载中 …」显示在两处顶部状态栏的
-- 同步图标文字上（首页 header 的 sync_text、正文快捷面板的 sync_label），
-- 让后台过程无需再弹微提示卡也能被看见。
--
-- 设计要点：
--   · 进程内单例：书架实例与阅读器实例共享同一份状态（和 shared.lua 同理）。
--   · 只改文字、不重建控件：首页走 HomeView.update_header（原地 setText），
--     正文只改 header.sync_label 并在面板展开时 updateFromOptions，收起时不复活面板。
--   · 空闲时回落到 base（已连接 / 已断开），由外部心跳维护 base。
--   · 纯显示通道，失败/结果类提示仍走 showInfo，不在本模块处理。
local _ = require("gettext")

local M = {}

local current        -- 当前操作状态文字，nil = 空闲
local base           -- 连接状态文字（已连接 / 已断开 / 连接中）
local network_ready  -- 网络是否联通：true=已连接，false=已断开/连接中，nil=未知

local function home_update(text)
    local ok, HomeView = pcall(require, "xread.miui.home_view")
    if not ok or not HomeView then return end
    pcall(HomeView.update_header, { sync_text = text })
end

local function reader_update(text)
    local ok, SHARED = pcall(require, "xread.shared")
    if not ok or not SHARED then return end
    local panel = SHARED.panel
    if not panel or not panel.opts then return end
    local header = panel.opts.header
    if not header then return end
    local changed = tostring(header.sync_label or "") ~= tostring(text or "")
    header.sync_label = text
    -- 面板收起时绝不 updateFromOptions：它会把 closed 置回 false、把面板“复活”，
    -- 导致后台任务期间工具栏反复拦截点击（点了没反应）。收起时只更新文本即可。
    if changed and not panel.closed and type(panel.updateFromOptions) == "function" then
        pcall(panel.updateFromOptions, panel, panel.opts)
    end
end

local function effective()
    -- 网络未联通（已断开 / 连接中）优先级最高：一切操作都建立在网络联通之上，
    -- 断网时再显示「下载中/同步中」毫无意义，必须先把「已断开」亮给用户。
    if network_ready == false then
        if base and base ~= "" then return base end
    end
    if current and current ~= "" then return current end
    if base and base ~= "" then return base end
    return nil
end

--- 显示一个操作状态；重复设置同一文字不重绘。
function M.set(text)
    text = text and tostring(text) or nil
    if current == text then return end
    current = text
    local value = effective()
    if value ~= nil then
        home_update(value)
        reader_update(value)
    end
end

--- 清除操作状态，回落到正常连接状态。
function M.clear()
    if current == nil then return end
    current = nil
    local value = effective()
    if value ~= nil then
        home_update(value)
        reader_update(value)
    end
end

--- 更新连接状态（已连接 / 已断开 / 连接中）。
--- ready：网络是否联通（true=已连接，false=已断开/连接中）。缺省时按文字推断：
---   「已连接」→ 联通，「已断开/连接中」→ 未联通。
--- 联通性变化必须立即推送：断网要立刻盖过正在显示的「下载中/同步中」，
--- 复网也要立刻让被压住的操作状态重新显示。否则会停在过期状态。
function M.setBase(text, ready)
    text = text and tostring(text) or nil
    if ready == nil and text then
        if text == _("已连接") then ready = true
        elseif text == _("已断开") or text == _("连接中") then ready = false end
    end
    local connectivity_changed = (ready ~= nil and ready ~= network_ready)
    local text_changed = (base ~= text)
    if not connectivity_changed and not text_changed then return end
    base = text
    if ready ~= nil then network_ready = ready end
    -- 未联通时（含「已断开」→「连接中」这类文字切换）必须立即推送，
    -- 否则断网期间的状态变化会被 current 挡住，永远显示不出来。
    if text ~= nil and (connectivity_changed or current == nil or network_ready == false) then
        local value = effective()
        if value ~= nil then
            home_update(value)
            reader_update(value)
        end
    end
end

--- 静默同步连接状态与联通标志（不触发重绘）。
--- 首页重建时 sync_text 由 opts 直接渲染，这里只保证通道内部的 network_ready
--- 与之保持一致，避免随后有后台操作时用过期标志判断优先级。「连接中」按未联通处理。
function M.setQuiet(text, ready)
    text = text and tostring(text) or nil
    base = text
    if ready ~= nil then network_ready = ready and true or false end
end

--- 强制把当前有效状态推送到两处（新建工具栏后调用，避免 setBase 短路漏推）。
function M.refresh()
    local value = effective()
    if value ~= nil then
        home_update(value)
        reader_update(value)
    end
end

function M.get()
    return current
end

return M
