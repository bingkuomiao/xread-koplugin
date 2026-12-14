-- xread.koplugin/xread/feature/feature_book_cache.lua
-- 书架侧的书本操作：从后端移除书籍、整本预缓存（含人工中止）、漫画下载并打包 CBZ。
--
-- 从 main.lua 拆出（Batch 2），方法仍挂在同一个 XRead 类上。
-- 0.7.2：这个装配体原来是 1,458 行的单函数，0.6.263 先在同一文件里按链路拆成四块，
-- 现在四块各自独立成模块（xread/feature/cache/），本文件只留 setup 入口与装配顺序：
--   remove     ← 删书（确认 → 后端 → 本地文件 → 刷新书架）
--   download   ← 导出 EPUB 到本机
--   cache_ops  ← 删除流程入口 / 选书预缓存 / 整本缓存
--   comic_open ← 漫画预取、额度回收、下载当前话并打开
-- 漫画三件套（一话路径 / 漫画标记 / 区间打包）被三条链路共用，落在 cache/pack.lua。
local Pack = require("xread.feature.cache.pack")
local Remove = require("xread.feature.cache.remove")
local Download = require("xread.feature.cache.download")
local CacheOps = require("xread.feature.cache.cache_ops")
local ComicOpen = require("xread.feature.cache.comic_open")

local M = {}

function M.setup(env)
    local XRead = env.XRead
    -- 文件级漫画三件套需要的绑定只在这里落一次
    Pack.init(env)
    Remove.setup(env)
    Download.setup(env)
    CacheOps.setup(env)
    ComicOpen.setup(env)
end

return M
