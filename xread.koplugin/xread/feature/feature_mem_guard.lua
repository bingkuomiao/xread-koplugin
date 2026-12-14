-- xread/feature/feature_mem_guard.lua
-- 0.6.232：从 main.lua 拆出的内存水位线逻辑（原 XRead:memGuard / XRead:memGuardTick）。
-- 背景：Lua 堆只在「开书/关书」这种大动作后才会自然回落，长时间读书时封面解码、
-- 目录分段缓存、正文 HTML 会一路涨；真机 512MB 机型上主要表现为越读越卡。
-- 两条线：soft 只做一次 full GC + 章节缓存降到半额度；hard 再加清 KOReader
-- ImageCache + SHARED.cover_paths（会重下封面，但换来可用性）。
-- 只做「贵但偶发」的动作，不进热路径；调用点是开书完成、关书回首页、以及每 20 次翻章。
local M = { name = "mem_guard" }
local Plog = require("xread.core.plog")

M.SOFT_MB = 180
M.HARD_MB = 260
M.TICK_EVERY = 20
local ticks = 0

--- 返回 (heap_mb, acted)。act 表示是否真的做过回收。
--- soft_override / hard_override 只给验收用（26_mem_guard_unit 需要把阈值压到 MB 级），
--- 生产调用点永远不传，仍然读设置。
--- ctx 需要：guard / SHARED
function M.guard_now(self, ctx, tag, soft_override, hard_override)
    local guard, SHARED = ctx.guard, ctx.SHARED
    local MEM_SOFT_MB, MEM_HARD_MB = M.SOFT_MB, M.HARD_MB
    local soft = tonumber(soft_override) or tonumber(self:getSetting("mem_soft_mb", tostring(MEM_SOFT_MB))) or MEM_SOFT_MB
    local hard = tonumber(hard_override) or tonumber(self:getSetting("mem_hard_mb", tostring(MEM_HARD_MB))) or MEM_HARD_MB
    if hard <= soft then hard = soft + 40 end
    local before = collectgarbage("count") / 1024
    if before < soft then return before, false end
    collectgarbage("collect")
    local mid = collectgarbage("count") / 1024
    local acted = false
    if mid >= soft then
        guard(function()
            local cc = self.chapter_cache
            if cc and cc.gcSoon then
                local limit = tonumber(self:getSetting("chapter_cache_mb", 64)) or 64
                local eff = (mid >= hard) and math.max(8, math.floor(limit / 4))
                    or math.max(16, math.floor(limit / 2))
                cc:gcSoon(eff, nil, 0)
                acted = true
            end
            -- 0.6.280：封面缓存原来完全不在额度里（只按删书清），
            -- 和章节分片同一笔磁盘账，这里一起收：上限固定 32MB，
            -- 封面随时可重下，删错了最坏是多一次下载。
            local cov = self.cover_cache
            if cov and cov.trim then
                guard(function()
                    local rm, freed = cov:trim(32)
                    if rm and rm > 0 then
                        Plog.dlog("cover_trim", "removed=%d freed=%d", rm, freed)
                    end
                end)
            end
        end)
    end
    if mid >= hard then
        guard(function()
            -- 0.6.231：Cache.cache 只在打开过带缓存文档后才有值，未打开时索引 nil 抛错，
            -- 旧写法被裸 pcall 静默吞掉，硬阈值那次 clear 实际没生效。逐层判空。
            local Cache = package.loaded["cache"]
            if Cache and Cache.cache and Cache.clear then Cache:clear() end
        end)
        guard(function() SHARED.cover_paths = nil end)
        collectgarbage("collect")
        acted = true
    end
    Plog.dlogw("mem_guard", "tag=%s heap=%.0f->%.0fMB soft=%d hard=%d acted=%s",
        tostring(tag), before, collectgarbage("count") / 1024, soft, hard, tostring(acted))
    return collectgarbage("count") / 1024, acted

end

--- 每翻 M.TICK_EVERY 章轻量检查一次，避免每次跳章都算一遍堆。
function M.guard_tick(self, ctx, tag)
    ticks = ticks + 1
    if ticks % M.TICK_EVERY ~= 0 then return end
    self:memGuard(tostring(tag or "tick"))
end

return M
