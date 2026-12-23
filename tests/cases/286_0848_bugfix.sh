#!/bin/bash
# TC-286 0.8.51：真机反馈修复：账号/检查更新 SHARED 作用域、目录缓存项底色与面板区分
CASE_ID="286_0848_bugfix"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-286 0.8.51 账号/检查更新/目录项底色修复"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<"PY"
import os, re, subprocess
from pathlib import Path
plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

assert __import__("os").environ["XREAD_VERSION_LINE"] in read("_meta.lua"), "版本号与 _meta.lua 不一致"

# 1) 账号管理：闭包内不能引用未定义全局 SHARED，应捕获局部的 Shared
acc = read("xread/menus/account.lua")
assert not re.search(r'(?<![A-Za-z0-9_.])SHARED\.', acc), "account.lua 仍残留全局 SHARED 引用"
assert acc.count("Shared.services.settings_log.getSetting") >= 6
assert acc.count("Shared.services.settings_log.saveSetting") == 3
assert "Shared.services.backend.flushConnStatus" in acc

# 2) 测试管理：同级局部 Shared 不应写成 SHARED
mt = read("xread/menus/test.lua")
assert not re.search(r'(?<![A-Za-z0-9_.])SHARED\.', mt), "menus/test.lua 仍残留全局 SHARED 引用"
assert mt.count("Shared.services.settings_log.saveSetting") == 2

# 3) 检查更新子进程：顶层函数显式接收 Shared，不能依赖全局 SHARED
up = read("xread/menus/update.lua")
jobs = read("xread/menus/update_jobs.lua")
assert "function api.childUpdateCheck(self, path, Shared, checkBest)" in jobs
assert "function api.runUpdateCheckAsync(plugin, on_done, timeout_s, Shared, checkBest)" in jobs
assert "Shared.services.settings_log.getSetting(self, k, d)" in jobs
assert "Shared.services.settings_log.getSetting(plugin, k, d)" in jobs
assert not re.search(r'(?<![A-Za-z0-9_.])SHARED\.', jobs), "update_jobs 仍引用全局 SHARED"
assert "UpdateJobs.childUpdateCheck(self, result_path, SHARED, checkUpdateBest)" in up
assert "UpdateJobs.runUpdateCheckAsync(self, on_result, 25, SHARED, checkUpdateBest)" in up

# 4) hero_info 补简介后的重建回调需继续透传 SHARED
hi = read("xread/home/hero_info.lua")
assert "function M.build(self, hero_book, cover_paths, SHARED)" in hi
assert "function() return M.build(self, hero_book, cover_paths, SHARED) end)" in hi

# 5) 目录项：已缓存项底色不再与右侧底板 COLOR_GRAY_D 相同
cv = read("xread/book/catalog_view.lua")
row = read("xread/book/catalog_row.lua")
assert "return Blitbuffer.COLOR_GRAY_B, Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_GRAY_7" in row
seg = cv[cv.index("local right = FrameContainer:new{"):]
seg = seg[:seg.index("local footer_bar = Pager.footer")]
assert "background = Blitbuffer.COLOR_GRAY_D" in seg, "目录右侧底板被意外改动"
assert "return Blitbuffer.COLOR_WHITE, Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_GRAY_9" in row

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/menus/account.lua", "xread/menus/test.lua", "xread/menus/update.lua", "xread/menus/update_jobs.lua",
            "xread/home/hero_info.lua", "xread/book/catalog_view.lua", "xread/book/catalog_row.lua", "_meta.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (plugin / rel)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("bugfix_0848_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.51 静态契约未通过"

LUA_TEST="/tmp/xread_0848_account_no_global_test.lua"
cat > "$LUA_TEST" <<'LUA'
local plugin_root = assert(arg[1])
SHARED = nil
local calls = {}
package.preload["gettext"] = function() return function(s) return s end end
package.preload["xread.uikit.util"] = function() return { nickname_width_ok = function() return true end, nickname_limit_text = function() return "最长" end } end
local dialog
package.preload["xread.panels.form_panel"] = function()
    return { show = function(opts) dialog = opts; return opts end }
end
package.path = plugin_root .. "/?.lua;" .. package.path
local Account = dofile(plugin_root .. "/xread/menus/account.lua")
local shared = {
    services = {
        menu_entries = {},
        settings_log = {
            getSetting = function(self, k, d) calls[#calls + 1] = "get:" .. tostring(k); return d end,
            saveSetting = function(self, k, v) calls[#calls + 1] = "save:" .. tostring(k) end,
        },
        backend = {
            _syncCredentials = function() calls[#calls + 1] = "sync" end,
            flushConnStatus = function() calls[#calls + 1] = "flush" end,
        },
        home = { refreshHomeIfOpen = function() calls[#calls + 1] = "refresh" end },
    },
}
Account.setup{ XRead = {}, SHARED = shared }
local self = {}
assert(type(shared.services.menu_entries.showAccountManage) == "function")
shared.services.menu_entries.showAccountManage(self)
assert(dialog and dialog.title == "账号管理")
assert(self._form_panel_dialog ~= nil)
dialog.on_save({ nickname = "测试", username = "u", password = "p" })
dialog.on_after_close(true)
local seen = {}
for _, c in ipairs(calls) do seen[c] = true end
for _, need in ipairs({ "get:nickname", "get:username", "get:password", "save:nickname", "save:username", "save:password", "sync", "flush", "refresh" }) do
    assert(seen[need], "账号管理流程缺少调用: " .. need)
end
print("0848_account_no_global=1")
LUA
/opt/koreader/lib/koreader/luajit "$LUA_TEST" "$PLUGIN_SRC" || fail "账号管理无全局 SHARED 运行测试失败"

case_finish