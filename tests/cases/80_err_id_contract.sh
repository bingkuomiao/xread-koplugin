#!/bin/bash
# TC-80 Err.safe 的 err_id 契约（0.6.211 / A3）
# 验收：异常返回 false + E<模块><4位>；成功原样透传多返回值。
CASE_ID="80_err_id_contract"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-80 Err.safe err_id 契约"

/opt/koreader/lib/koreader/luajit - "$PLUGIN_SRC" <<'LUA' 2>&1 | tee -a "$CASE_LOG"
local root = arg[1]
package.path = root .. "/?.lua;" .. package.path
package.loaded["logger"] = { warn = function() end }
local Err = require("xread.core.err")
local ok, id = Err.safe("misc", "unit.fail", nil, function() error("boom") end)
assert(ok == false, "异常必须返回 false")
assert(type(id) == "string", "异常必须返回 err_id")
assert(id:match("^E[X]%d%d%d%d$"), "err_id 格式错误: " .. tostring(id))
local ok2, v1, v2 = Err.safe("misc", "unit.ok", nil, function() return 42, "x" end)
assert(ok2 == true and v1 == 42 and v2 == "x", "成功必须原样透传")
print("err_id_contract=1 id=" .. id)
LUA
rc=${PIPESTATUS[0]}
[ "$rc" -eq 0 ] || fail "Err.safe err_id 契约未通过 (rc=$rc)"

case_finish
