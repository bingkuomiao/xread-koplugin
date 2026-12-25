#!/bin/bash
# TC-316 0.8.82：诊断日志版本标记/升级边界/日志轮转头/诊断包 runtime_version
CASE_ID="316_0882_version_log_markers"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-316 0.8.82 日志版本标记与升级边界"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
plugin = Path(os.environ["PLUGIN_SRC"])
import xread_contract as C
def read(rel): return C.read_text(rel, plugin)

assert os.environ["XREAD_VERSION_LINE"] in read("_meta"), "版本号与 _meta 不一致"

sl = read("core/settings_log")
for needle in (
    "=== session start version=%s runtime_version=%s data=%s",
    "=== log file start version=%s runtime_version=%s reason=%s data=%s",
    "=== runtime switched %s -> %s",
    "runtime_version.txt",
    "function api.runtimeVersion()",
    "function api.logBoundary(text)",
    "M.runtimeVersion = api.runtimeVersion",
    "M.logBoundary = api.logBoundary",
    "logger.xreadLogBoundary = api.logBoundary",
    "logger.xreadRuntimeVersion = api.runtimeVersion",
):
    assert needle in sl, "日志版本标记缺失: %s" % needle
i_rotate = sl.index("guard(rotate_log_if_needed)\n    guard(function()\n        local vpath")
i_header = sl.index("=== session start version=%s runtime_version=%s data=%s")
assert i_rotate < i_header, "启动应先轮转旧日志再写 session header"

diag = read("core/diag")
up = read("menus/updater_package")
assert "upgrade applied package=%s runtime=%s restart_required=true" in up, "缺少升级落盘边界日志"
assert "logger.xreadLogBoundary" in up and "logger.xreadRuntimeVersion" in up, "升级日志未接入日志服务"
assert 'require("xread.core.settings_log")' not in up and 'require("xread.core.settings_log")' not in diag, \
    "升级/诊断模块不应新增指向日志服务的静态依赖边"

assert '"runtime_version=" .. runtime_ver' in diag, "诊断包 info.txt 缺少 runtime_version"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("core/settings_log", "menus/updater_package", "core/diag", "_meta"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(rel, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0882_version_log_markers=1")
PY
[ "$?" -eq 0 ] || fail "0.8.82 日志版本标记静态契约未通过"

TMP=$(mktemp -d /tmp/xread_verlog_XXXX)
META_REL="$(xread_rel _meta)"
LOG_REL="$(xread_rel core/settings_log)"
mkdir -p "$TMP/plugin" "$TMP/diag"
printf 'return { fullname = "阅读X", version = "0.8.82" }\n' > "$TMP/plugin/$META_REL"
printf '[12-25 14:00:00] === session start version=0.8.81 data=/tmp\n[12-25 14:01:00] old runtime line\n' > "$TMP/diag/xread_debug.log"

/opt/koreader/lib/koreader/luajit - "$PLUGIN_SRC/$LOG_REL" "$TMP" <<'LUA'
local src, tmp = arg[1], arg[2]
local logger_stub = { info=function() end, warn=function() end, err=function() end, dbg=function() end }
package.preload["logger"] = function() return logger_stub end
package.preload["util"] = function()
    return { makePath = function(p) os.execute("mkdir -p '" .. p .. "'") end }
end
package.preload["xread.core.timer"] = function() return { now = os.time } end
package.preload["xread.core.paths"] = function()
    return {
        bookDir = function() return tmp .. "/book" end,
        diagDir = function() return tmp .. "/diag" end,
        debugLogPath = function() return tmp .. "/diag/xread_debug.log" end,
    }
end
package.preload["xread.core.plog"] = function()
    return { setWriter = function() end, set = function() end }
end
package.preload["xread.core.err"] = function()
    return {
        scope = function()
            return { safe = function(fn, ...) return pcall(fn, ...) end }
        end,
        probe = function(_, _, fn, ...) return pcall(fn, ...) end,
    }
end
package.preload["xread.core.trace"] = function() return {} end

local M = assert(loadfile(src))()
local shared = {
    services = {},
    hooks = { register = function() end },
    runtime = { get = function() return nil end },
}
M.setup({ XRead = {}, SHARED = shared })
assert(type(M.runtimeVersion) == "function" and type(M.logBoundary) == "function", "日志服务未导出版本接口")
local api = shared.services.settings_log
local plugin = {
    path = tmp .. "/plugin",
    settings = {
        data = { log_level = "debug" },
        readSetting = function(self, k) return self.data[k] end,
    },
}
api.initLogTap(plugin)
assert(M.runtimeVersion() == "0.8.82", "运行期版本未固定为启动时版本: " .. tostring(M.runtimeVersion()))
assert(type(logger_stub.xreadLogBoundary) == "function" and logger_stub.xreadRuntimeVersion() == "0.8.82",
    "logger 未挂升级日志边界/runtimeVersion 回调")

local function slurp(p)
    local f = assert(io.open(p, "r")); local s = f:read("*a"); f:close(); return s
end
local logp = tmp .. "/diag/xread_debug.log"
local s = slurp(logp)
assert(s:find("=== session start version=0.8.82 runtime_version=0.8.82 data=", 1, true), "缺少新会话双版本头")
assert(s:find("=== runtime switched 0.8.81 -> 0.8.82", 1, true), "缺少版本切换标记")
assert(slurp(tmp .. "/diag/runtime_version.txt"):find("0.8.82", 1, true), "未写入 runtime_version.txt")

api.logBoundary("upgrade applied package=0.8.82 runtime=0.8.81 restart_required=true")
assert(slurp(logp):find("=== upgrade applied package=0.8.82 runtime=0.8.81 restart_required=true", 1, true),
    "缺少升级落盘边界日志")

local f = assert(io.open(logp, "a"))
f:write(string.rep("old log filler " .. string.rep("x", 200) .. "\n", 12000))
f:close()
local pad = string.rep("rotate-check-padding-", 60)
for _ = 1, 280 do api.logBoundary(pad) end
assert(io.open(logp .. ".1", "r"), "超过 2MB 后未轮转到 .1")
local ns = slurp(logp)
assert(ns:find("=== log file start version=0.8.82 runtime_version=0.8.82 reason=rotate", 1, true),
    "运行期轮转后新文件缺少版本头")
print("luajit_runtime_version_log=1")
LUA
rc=$?
[ "$rc" -eq 0 ] || fail "日志版本标记运行期断言失败 (rc=$rc)"
rm -rf "$TMP"

case_finish