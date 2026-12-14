-- xread.koplugin/xread/feature/cache/guard.lua
-- 缓存域统一的异常守卫：Err.safe 的「cache」前缀绑定（语义与 pcall 一致）。
-- 0.7.2：从 feature_book_cache.lua 搬出，四个装配块共用一份，不再各自抄一遍。
local Err = require("xread.core.err")

return function(fn, ...)
    return Err.safe("cache", "cache.guard", nil, fn, ...)
end
