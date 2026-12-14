-- Pure header geometry: each visible item keeps its intrinsic/touch width,
-- while every intervening blank interval receives the same width.
-- 0.7.6：首页与正文顶栏共用这一份排布。opts 只切换两端原本就不同的边界策略，
-- 不改「自然宽度 + 均分空白」的核心算法：
--   no_drop     不丢格（正文窄屏宁可缩窄每格，也不能把状态项藏掉）
--   shrink      放不下时按比例缩窄每格而不是丢格
--   no_remainder 不把除不尽的 1px 分给前几格（正文末格吃掉全部剩余）
--   last_fills  最后一格补到行尾
local UiScale = require("xread.xreadui.ui_scale")
local M={}
function M.arrange(available,items,min_gap,opts)
    available=math.max(1,math.floor(tonumber(available) or 1))
    min_gap=math.max(0,math.floor(tonumber(min_gap) or 0))
    opts=opts or {}
    local remaining={}
    for _,entry in ipairs(items or {}) do
        remaining[#remaining+1]={key=entry.key,width=math.max(1,math.floor(tonumber(entry.width) or 1)),
            make=entry.make,callback=entry.callback,priority=entry.priority or 0,ref=entry.ref}
    end
    local function needed()
        local n=#remaining
        local sum=math.max(0,n-1)*min_gap
        for _,entry in ipairs(remaining) do sum=sum+entry.width end
        return sum
    end
    -- On exceptionally narrow devices remove lowest-value status cells first.
    -- The title, Wi-Fi and menu are never removed by overflow fallback.
    while not opts.no_drop and #remaining>1 and needed()>available do
        local worst,worst_priority
        for i,entry in ipairs(remaining) do
            if entry.priority>0 and (not worst_priority or entry.priority>worst_priority) then
                worst,worst_priority=i,entry.priority
            end
        end
        if not worst then break end
        table.remove(remaining,worst)
    end
    -- Extremely narrow viewports may not even hold title + Wi-Fi + tools.
    -- Keep the menu reachable; hide the decorative title before the network
    -- status, and preserve minimum tap widths whenever space permits.
    local function total_width()
        local total=0
        for _,entry in ipairs(remaining) do total=total+entry.width end
        return total
    end
    local function drop(key)
        for i,entry in ipairs(remaining) do
            if entry.key==key then table.remove(remaining,i);return true end
        end
        return false
    end
    while not opts.no_drop and #remaining>1 and total_width()+math.max(0,#remaining-1)*min_gap>available do
        if not drop("title") and not drop("wifi") then table.remove(remaining,1) end
    end
    if #remaining==1 and remaining[1].width>available then
        remaining[1].width=available
    end
    local n=#remaining
    if n==0 then return remaining end
    local content=0
    for _,entry in ipairs(remaining) do content=content+entry.width end
    local extra=math.max(0,available-content)
    local gap=n>1 and math.floor(extra/(n-1)) or 0
    local remainder=(n>1 and not opts.no_remainder) and extra%(n-1) or 0
    -- 正文窄屏：不丢格，先压到最小间距，再按比例缩窄每格（每格内部会截断文字）。
    if opts.shrink and gap<min_gap then
        gap=min_gap
        local need=content+gap*(n-1)
        if need>available then
            local scale=available/math.max(1,need)
            content=0
            for _,entry in ipairs(remaining) do
                entry.width=math.max(UiScale.dp(22,20,28),math.floor(entry.width*scale))
                content=content+entry.width
            end
            gap=n>1 and math.max(0,math.floor((available-content)/(n-1))) or 0
        end
    end
    -- 正文末格一直顶到行尾；首页保持原来的自然宽度，末尾留白。
    if opts.last_fills and n>0 then
        local used=0
        for i=1,n-1 do used=used+remaining[i].width+gap+((not opts.no_remainder and i<=remainder) and 1 or 0) end
        remaining[n].width=math.max(1,available-used)
    end
    local cursor=n==1 and math.max(0,math.floor((available-content)/2)) or 0
    for i,entry in ipairs(remaining) do
        entry.x=cursor
        cursor=cursor+entry.width
        if i<n then cursor=cursor+gap+((not opts.no_remainder and i<=remainder) and 1 or 0) end
    end
    return remaining
end
return M
