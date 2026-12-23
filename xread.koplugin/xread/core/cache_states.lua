-- xread/core/cache_states.lua
-- 0.6.299：目录「这一屏的缓存状态」唯一实现。
--
-- 同一屏 12 行的状态过去在三个地方各算一遍：
--   ① CatalogView:init 建行时逐个 cache_fn（12 次 state()）
--   ② 紧接着 _cacheSignature() 再算一遍（同样 12 次，同一瞬间同一页，纯重复）
--   ③ _refreshCacheRows() 检测到变化后再算一遍（这一遍是必要的，但口径必须与签名一致）
-- 三个入口各写一遍循环，上一轮「灰块散落 / 该刷新时不刷新」正是口径漂移的结果。
-- 现在统一成一次遍历：states[bi] = "active" | "cached" | nil，同时拼出签名串；
-- 建行、签名、刷色共用同一份快照。
local M = {}
--- 本页屏幕格位 → chapters 下标（与目录渲染的 bookIndex 完全一致）
-- @param chapter_count 章节总数
-- @param page 1-based 页码
-- @param page_size 每页行数
-- @param desc 是否倒序（倒序时第 pos 格对应 chapter_count - pos + 1）
-- @return table 下标数组（按屏幕从上到下）
function M.indexes(chapter_count, page, page_size, desc)
    local out = {}
    local count = tonumber(chapter_count) or 0
    local size = math.max(1, tonumber(page_size) or 12)
    local p = math.max(1, tonumber(page) or 1)
    local first = (p - 1) * size + 1
    local last = math.min(count, first + size - 1)
    for pos = first, last do
        out[#out + 1] = desc and (count - pos + 1) or pos
    end
    return out
end
--- 一次遍历算出状态表与签名串
-- @param cache_fn function(bi) → "active" | "cached" | nil
-- @return states table { [bi] = state }，sig string（按屏幕顺序，逗号分隔）
function M.collect(chapter_count, page, page_size, desc, cache_fn)
    local states, parts = {}, {}
    if type(cache_fn) ~= "function" then return states, "" end
    for _, bi in ipairs(M.indexes(chapter_count, page, page_size, desc)) do
        local st = cache_fn(bi)
        states[bi] = st
        parts[#parts + 1] = tostring(st or "")
    end
    return states, table.concat(parts, ",")
end
M.ACTIVE = 2.0        -- 秒：开书/刚变化后的间隔
M.SLOW = 4.0          -- 秒：静止期的间隔
M.SLOW_AFTER = 20     -- 秒：静止超过这么久开始降频
M.MAX_IDLE = 160      -- 秒：累计静止满这么久自停（与旧口径 2s×80 相同）
--- 下一拍该等多久
-- @param idle 已经静止了多少秒（有变化时应被重置为 0）
function M.interval(idle)
    if (tonumber(idle) or 0) >= M.SLOW_AFTER then return M.SLOW end
    return M.ACTIVE
end
--- 是否该停（静止超过 MAX_IDLE）
function M.should_stop(idle)
    return (tonumber(idle) or 0) >= M.MAX_IDLE
end
return M
