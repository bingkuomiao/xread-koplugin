-- xread/core/json.lua — 统一 JSON 编解码出口（0.6.259）
--
-- 背景：KOReader 自带两份 json —— common/json.lua（LuaJSON）与 common/dkjson.lua。
-- 内置 LuaJSON 的 decode 走 lpeg 语法；某些设备/精简包缺 lpeg.so 时，
-- require("json") 依然「成功」返回一个表，但表里没有 decode。
-- 只看 require 是否抛错的调用方会拿到空壳：此后每次解码都静默失败，
-- 表现为书架/目录/正文全空，或「检查更新」永远失败（[ERR] err=not a function）。
-- 本模块把「有 decode 才算可用」这条判定收在一处，其余文件只认这个出口。
local Err = require("xread.core.err")

local M = {}

local function usable(m)
    return type(m) == "table" and type(m.decode) == "function"
end

-- 可选依赖探测：缺 lpeg / 缺 dkjson 都属正常，用静默 probe，不写 [ERR]。
local impl, tag = nil, "none"
local ok, mod = Err.probe("misc", "json.builtin", require, "json")
if ok and usable(mod) then impl, tag = mod, "builtin" end
if not impl then
    ok, mod = Err.probe("misc", "json.dkjson", require, "dkjson")
    if ok and usable(mod) then impl, tag = mod, "dkjson" end
end

M.impl = impl
M.reason = tag

--- 解码：失败一律抛错，交给调用方的 guard/probe 记录（保持原有语义）。
function M.decode(s)
    if type(s) ~= "string" then error("json.decode: 入参不是字符串", 0) end
    if not impl then error("json.decode: 无可用 JSON 库（json/dkjson 都缺 decode）", 0) end
    local ok_d, res = Err.probe("misc", "json.decode", impl.decode, s, 1, nil)
    if not ok_d then error("json.decode: " .. tostring(res), 0) end
    return res
end

--- 编码：同样失败即抛错。
function M.encode(v)
    if not impl then error("json.encode: 无可用 JSON 库", 0) end
    local ok_e, res = Err.probe("misc", "json.encode", impl.encode, v)
    if not ok_e or type(res) ~= "string" then
        error("json.encode: " .. tostring(res), 0)
    end
    return res
end

--- 一行摘要，供启动日志自证用的是哪个实现。
function M.brief()
    return string.format("json=%s", tostring(M.reason))
end

return M
