-- 首页分节缓存的运行参数。
-- 0.6.294：本文件原是从外部视觉层项目整包搬来的 470 行配置表，绝大多数键在本插件里
-- 没有任何引用，且带着外部项目的品牌名、插件目录名和更新清单地址。这里收口成
-- 真正被引用的三个键，其余一律删除（引用点：xread/home/layout.lua 的
-- HOME_SECTION_CACHE_LAYERS，xread/xreadui/home_view.lua 的两个 clean_refresh_delay）。
local C = {
    HOME_SECTION_CACHE_LAYERS = 3,
    HOME_SECTION_CLEAN_REFRESH_DELAY = 2.8,
    HOME_SECTION_CLEAN_REFRESH_DELAY_LOW = 5.0,
}

return C
