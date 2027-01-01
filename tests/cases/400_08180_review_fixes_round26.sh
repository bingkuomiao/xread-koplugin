#!/bin/bash
# TC-400 0.8.180 审查修复第二十六轮：中断更新恢复必须使用 plugin_root/e.rel 拼接目标路径
CASE_ID="400_08180_review_fixes_round26"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-400 审查修复第二十六轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY2'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
up = C.read_text("menus/updater_package", plugin)
rec = up[up.index("function Updater:recoverInterruptedInstall"):]
rec = rec[:rec.index("function Updater:installArchive")]
assert 'local target = journal_root .. "/" .. e.rel' in rec, "中断恢复目标路径未补目录分隔符"
assert 'local target = journal_root .. e.rel' not in rec, "中断恢复仍拼接缺少分隔符的路径"
# 语法检查：修改后的模块可被 luajit 正常加载编译
lj = "/opt/koreader/lib/koreader/luajit"
p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path("menus/updater_package", plugin)], capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 menus/updater_package: {p.stderr}"
print("review_fixes_round26_static=PASS")
PY2
[ "$?" -eq 0 ] || fail "第二十六轮审查修复静态契约未通过"

TTMP="$(mktemp -d /tmp/xread_upd_recover.XXXXXX)"
trap 'rm -rf "$TTMP"' EXIT
PKG="xread.koplugin_v0.8.180_recovery"
mkdir -p "$TTMP/plugin" "$TTMP/update/$PKG.bak"
printf 'OLD\n' > "$TTMP/plugin/_meta.lua"
printf 'NEW\n' > "$TTMP/plugin/newfile.lua"
printf 'OLD\n' > "$TTMP/update/$PKG.bak/_meta.lua"
cat > "$TTMP/update/$PKG.journal" <<EOF
plugin_root=$TTMP/plugin/
backup_dir=$TTMP/update/$PKG.bak
old	_meta.lua
new	newfile.lua
EOF

PLUGIN_SRC="$PLUGIN_SRC" UPD_ROOT="$TTMP/update" PLUGIN_ROOT="$TTMP/plugin/" /opt/koreader/lib/koreader/luajit - <<'LUA'
local plugin_src = assert(os.getenv("PLUGIN_SRC"))
local upd_root = assert(os.getenv("UPD_ROOT"))
local plugin_root = assert(os.getenv("PLUGIN_ROOT"))
package.path = plugin_src .. "/?.lua;" .. package.path

local function shell_quote(s)
    return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end
local lfs = {}
function lfs.attributes(p, what)
    local mode
    local hd = io.popen("test -d " .. shell_quote(p) .. " && echo d || echo n")
    local rd = hd:read("*l"); hd:close()
    if rd == "d" then
        mode = "directory"
    else
        local hf = io.popen("test -f " .. shell_quote(p) .. " && echo f || echo n")
        local rf = hf:read("*l"); hf:close()
        if rf == "f" then mode = "file" end
    end
    if not mode then return nil end
    if what == "mode" then return mode end
    return { mode = mode }
end
function lfs.dir(dir)
    local h = assert(io.popen("ls -a1 " .. shell_quote(dir)))
    local function next_line()
        local line = h:read("*l")
        if line == nil then h:close() end
        return line
    end
    return next_line
end
package.preload["ffi/util"] = function()
    return { purgeDir = function(path) os.execute("rm -rf " .. shell_quote(path)) end }
end

local function probe(fn, ...)
    local ok, r = pcall(fn, ...)
    if ok then return true, r end
    return false, r
end
local function guard(fn, ...)
    local ok, r = pcall(fn, ...)
    if ok then return r end
    error(r, 0)
end
local function guardText(fn, ...)
    local ok, a, b = pcall(fn, ...)
    if ok then return true, a, b end
    return false, a, b
end
local logger = { info = function() end, warn = function() end }
local Updater = { getPluginRoot = function() return plugin_root end }
local M = require("xread.menus.updater_package")
M.setup{
    Updater = Updater,
    Err = { safe = function(a, b, c, fn, ...) local ok, r = pcall(fn, ...); return ok, r end },
    guard = guard,
    guardText = guardText,
    probe = probe,
    lfs = lfs,
    md5lib = { sumFile = function() return "0" end },
    logger = logger,
    archiveExt = function() return ".zip" end,
    paths_update = function() return upd_root end,
    paths_update_local = function() return upd_root .. "/local" end,
    parseVersionFromFile = function() return "0.8.180" end,
    parseVersionFromName = function() return "0.8.180" end,
}
Updater.plugin_root = plugin_root
local recovered = Updater:recoverInterruptedInstall()
assert(recovered == 1, "应恢复 1 个中断安装 journal，实际 " .. tostring(recovered))
local function read(p)
    local f = assert(io.open(p, "r"))
    local s = f:read("*a"); f:close(); return s
end
local function exists(p)
    local f = io.open(p, "r")
    if f then f:close(); return true end
    return false
end
assert(read(plugin_root .. "_meta.lua") == "OLD\n", "旧文件未被恢复到正确目标路径")
assert(not exists(plugin_root .. "newfile.lua"), "新文件未被从正确目标路径删除")
assert(not exists(upd_root .. "/xread.koplugin_v0.8.180_recovery.journal"), "恢复日志未删除")
local wrong_sibling = plugin_root:gsub("/+$", "") .. "_meta.lua"
assert(not exists(wrong_sibling), "恢复不得写入缺少分隔符的同级路径")
print("review_fixes_round26_runtime=PASS")
LUA
[ "$?" -eq 0 ] || fail "第二十六轮中断恢复运行态用例未通过"

case_finish
