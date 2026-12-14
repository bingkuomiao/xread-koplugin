-- xread.koplugin/xread/feature/cache/guard.lua
-- 缓存域统一的异常守卫：Err.safe 的「cache」前缀绑定（语义与 pcall 一致）。
-- 0.7.2：从 feature_book_cache.lua 搬出，四个装配块共用一份，不再各自抄一遍。
-- 0.7.3：改成 Err.scope 绑定，与全仓其他守卫同一口径；op 仍是 cache.guard，
-- 日志里的 mod/op 与用户已经报过的 E 号一字不变。
local Err = require("xread.core.err")

return Err.scope("cache", "cache.guard").safe
