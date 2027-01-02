#!/bin/bash
# TC-443 0.8.222 Err.report 去重签名截断修复回归
# 背景：core/err.lua 的 Err.report 用 tostring(err):sub(1, 80) 作为 20s 去重签名，
# 按裸字节截断前 80 字节：共享前 80 字节但后缀不同的真实错误会被误判为重复，
# 后续错误只打 [ERRDUP] 折叠提示且省略 traceback，定位信息丢失；中文等多字节错误
# 还会在字符中间截断（仅用于内存 key，但比较口径同样失真）。
CASE_ID="443_08222_err_report_dedup_signature"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-443 Err.report 去重签名使用完整错误文本"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
err = C.read_text("core/err", plugin)
start = err.find("function Err.report(")
end = err.find("function Err.safe(", start)
assert start >= 0 and end > start, "未找到 Err.report 函数切片"
body = err[start:end]
assert "local err_text = tostring(err)" in body, "Err.report 应缓存完整错误文本 err_text"
assert "debug.traceback(err_text, 2)" in body and "or err_text" in body, "traceback 应复用完整 err_text"
assert "ctxText(ctx), err_text)" in body, "错误主日志应复用完整 err_text"
assert ":sub(1, 80)" not in body, "去重签名仍按裸字节截断前 80 字节"
assert 'tostring(op) .. "|" .. err_text' in body, "去重签名应包含完整 err_text"
p = subprocess.run(["/opt/koreader/lib/koreader/luajit", "-e",
                    "assert(loadfile([[%s]]))" % C.resolve_path("core/err", plugin)],
                   capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 core/err: {p.stderr}"
print("err_report_signature_static=PASS")
PY
[ "$?" -eq 0 ] || fail "Err.report 去重签名静态契约未通过"

PLUGIN_SRC="$PLUGIN_SRC" /opt/koreader/lib/koreader/luajit - <<'LUA'
local plugin = assert(os.getenv("PLUGIN_SRC"))
package.path = plugin .. "/?.lua;" .. plugin .. "/?/init.lua;" .. package.path

local warn_calls = {}
package.loaded["logger"] = {
    warn = function(...) warn_calls[#warn_calls + 1] = table.concat({...}, " ") end,
}
package.loaded["xread.core.trace"] = { open_trace = "trace-tc443" }
SHARED = { _test = true }

os.time = function() return 1700000000 end
local Err = require("xread.core.err")
local function has(substr, from)
    for i = from or 1, #warn_calls do
        if warn_calls[i]:find(substr, 1, true) then return true end
    end
    return false
end
local function count_prefix(prefix, from)
    local n = 0
    for i = from or 1, #warn_calls do
        if warn_calls[i]:sub(1, #prefix) == prefix then n = n + 1 end
    end
    return n
end

-- 两条错误共享前 80 字节，仅后缀不同：旧实现第二条会被误判为重复并省略 traceback。
local prefix = string.rep("A", 80)
local err1 = prefix .. ":first"
local err2 = prefix .. ":second"
local err3 = "中文错误前缀" .. string.rep("错", 30) .. ":甲"
local err4 = "中文错误前缀" .. string.rep("错", 30) .. ":乙"

Err.report("net", "shelf.fetch", "EN0001", { url = "u1" }, err1)
assert(has("id=EN0001"), "首条错误主日志缺失")
assert(has("[ERR] EN0001 "), "首条错误 traceback 缺失")
local after_first = #warn_calls

Err.report("net", "shelf.fetch", "EN0002", { url = "u2" }, err2)
assert(has("id=EN0002 mod=net op=shelf.fetch trace=trace-tc443 url=u2 err=" .. err2, after_first),
       "共享 80 字节前缀的不同错误应输出完整主日志")
assert(not has("[ERRDUP]", after_first), "共享 80 字节前缀的不同错误不应被折叠")
assert(has("[ERR] EN0002 "), "共享前缀的不同错误应保留自身 traceback")
local after_second = #warn_calls

-- 完全相同错误在一次窗口内再次出现：仍只折叠一次并保留 ERRDUP 计数。
Err.report("net", "shelf.fetch", "EN0003", { url = "u2" }, err2)
assert(has("xread [ERRDUP] EN0003 同一错误重复（累计 2 次），traceback 省略", after_second),
       "相同错误重复时未输出 ERRDUP 累计 2 次提示")
assert(not has("[ERR] EN0003 "), "相同错误重复时不应再次输出 traceback")
local after_dup = #warn_calls

-- 多字节错误按完整文本区分，不能在字节边界截断后误折叠。
Err.report("ui", "panel.build", "EU0001", nil, err3)
local after_cn1 = #warn_calls
Err.report("ui", "panel.build", "EU0002", nil, err4)
assert(has("id=EU0002 mod=ui op=panel.build trace=trace-tc443  err=" .. err4, after_cn1),
       "多字节错误共享 80 字节前缀时第二条主日志缺失")
assert(not has("[ERRDUP]", after_cn1), "多字节错误后缀不同不应折叠")
assert(has("[ERR] EU0002 "), "多字节错误第二条应保留自身 traceback")
assert(count_prefix("xread [ERRDUP]") == 1, "ERRDUP 折叠次数异常")
print("err_report_signature_runtime=PASS")
LUA
[ "$?" -eq 0 ] || fail "Err.report 去重签名运行态用例未通过"

case_finish
