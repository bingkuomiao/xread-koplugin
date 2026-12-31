#!/bin/bash
# TC-349 0.8.134 代码审查优先项 1-4 修复验收
# 覆盖：Subproc 原子写入、关于页异步登录/重复打开、书架与缓存异步拉书架、
# 手动同步排序 dirty 清理时机、关闭进度签名标记、_prev_end_action 启动恢复顺序。
CASE_ID="349_08135_review_p1_remaining"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-349 0.8.134 审查优先项 1-4 修复"

python3 - "$PLUGIN_SRC" <<'PY'
import re, sys
from pathlib import Path
import xread_contract as C
plugin = Path(sys.argv[1])

def rd(key):
    return C.read_text(key, plugin)

# 1) Subproc.write 原子发布（临时文件 + rename），writeAtomic 复用同一实现
sp = rd("core/subproc")
assert 'string.format("%s.tmp.%d.%d", tostring(path), os.time(), seq)' in sp, "Subproc.write 未使用唯一临时文件"
assert "if not ok or not okc or os.rename(tmp, path) == nil then" in sp, "Subproc.write 未原子 rename（或未校验 close）"
assert re.search(r"function M\.writeAtomic\(path, text\)\s+return M\.write\(path, text\)\s+end", sp), "writeAtomic 未复用原子写入"

# 2) 关于页：重复打开不再取消在途请求；补登录改异步且回调带代次守卫
ua = rd("menus/update_about")
i_show = ua.index("function api.showAboutPanel(self, edge_panel)")
i_cancel = ua.index("UpdateJobs.cancelAboutFetch(self)", i_show)
i_exist = ua.index("self._about_panel and self._about_panel.dialog", i_show)
assert i_exist < i_cancel, "showAboutPanel 仍在校验已有面板前取消在途请求"
assert "Backend.ensureLoginAsync(self, function(ok_login, login_err)" in ua, "关于页补登录未改异步"
assert "self.client:login(user, pass)" not in ua, "关于页仍残留主线程同步登录"
assert "if not alive() then return end" in ua[i_show:], "关于页异步登录回调未校验面板代次"
assert 'finishFetch(nil, nil, nil, tostring(login_err or "登录失败"))' in ua, "关于页异步登录失败未回写失败原因"

# 3) 书架：主线程同步登录/拉书架全部改后台任务；失败路径统一恢复首页心跳
bv = rd("book/bookshelf_view")
assert "self.client:getBookshelf(" not in bv, "bookshelf_view 仍残留主线程同步 getBookshelf"
assert "Backend.ensureLogin(self)" not in bv, "bookshelf_view 仍残留主线程同步 ensureLogin"
assert "Backend.ensureLoginAsync(self, function(ok_login)" in bv, "openShelf 未走异步登录"
assert 'Backend.clientTask(self, "shelf.fetch"' in bv, "书架拉取未走 Subproc.clientTask"
assert "guard(function() return c:getBookshelf() end)" in bv or "return c:getBookshelf()" in bv, "后台书架任务未用子进程客户端拉取"
assert "if not ok_open then restartHomeTicker(self) end" in bv, "openShelf 失败未恢复首页心跳"
assert "restartHomeTicker(self)" in bv.split("local function reportShelfFailure")[1].split("local function fetchShelfTask")[0], "异步取书架失败未恢复首页心跳"

co = rd("feature/cache/cache_ops")
assert "self.client:getBookshelf(" not in co, "cache_ops 仍残留主线程同步 getBookshelf"
assert "Backend.ensureLoginAsync(self, function(ok_login)" in co, "cache_ops 未走异步登录"
assert "guard(function() return c:getBookshelf() end)" in co, "cache_ops 未在子进程拉取书架"

# 4) 手动同步：先按 dirty 合并，确认 ordered 且本地顺序仍一致后才清理 dirty
hs = rd("feature/home_sync")
body = hs[hs.index("local function syncProgressFromHome(self, opts)"):hs.index("M.loginAsync = loginAsync")]
assert "local sync_urls = orderUrls(local_books)" in body, "手动同步未记录上传前本地顺序"
assert "local current = self.meta_cache:getShelf(nil) or local_books" in body, "手动同步未取当前本地书架合并"
assert body.index("self.meta_cache:mergeShelf(remote, current)") < body.index("clearOrderDirty()"), "手动同步仍先清 dirty 再合并"
assert "if res.ordered == true and sameUrls(orderUrls(current), sync_urls) then self.meta_cache:clearOrderDirty() end" in body, "手动同步清理 dirty 未校验 ordered/顺序一致"

# 5) 关书进度上传：单飞队列串行上传，入队成功才标记签名
cl = rd("quick/close")
i_spawn = cl.index("local startProgressUpload")
i_mark = cl.index("self._progress_uploaded_sig = sig")
assert i_spawn < i_mark, "进度上传签名仍在入队前标记"
assert "if self._progress_upload_active then return true end" in cl, "进度上传未串行化"
assert re.search(r"if queued then\s+self\._progress_uploaded_sig = sig", cl), "进度上传签名未放入入队成功分支"

# 6) _prev_end_action 启动恢复必须在阅读初始化写入 "nothing" 之前
main = rd("main")
i_left = main.index('readSetting("_prev_end_action")')
i_doc = main.index("if self.ui.document then", i_left)
assert i_left < i_doc, "_prev_end_action 启动恢复仍在 reader document 初始化之后"
assert 'SHARED.runtime:get("prev_end_action") == nil' in main, "启动恢复未避开当前进程已有阅读禁用态"
print("review_p1_remaining_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.8.134 审查优先项契约未通过"

LTMP="$(mktemp /tmp/xread_review_p1_remaining.XXXXXX.lua)"
trap 'rm -f "$LTMP"' EXIT
cat >"$LTMP" <<'LUA'
package.path = "./?.lua;" .. package.path
local logger = { info=function() end, warn=function() end, dbg=function() end, err=function() end }
package.loaded["logger"] = logger
package.loaded["gettext"] = function(s) return s end
package.loaded["ffi/util"] = {
    runInSubProcess = function() return 9001 end,
    isSubProcessDone = function() return true end,
    terminateSubProcess = function() end,
    sleep = function() end,
}
package.loaded["xread.core.poll"] = { every = function() return { cancel = function() end } end }
package.loaded["xread.core.err"] = {
    probe = function() return false end,
    safe = function(mod, op, ctx, fn, ...)
        local ok, err = pcall(fn, ...)
        if ok then return true, err end
        return false, "E-TEST", tostring(err)
    end,
}
local S = require("xread.core.subproc")
local base = "/tmp/xread_subproc_atomic_349_" .. tostring(os.time()) .. "_" .. tostring(math.random(100000, 999999))
local ok = S.write(base, '{"ok":true,"v":1}')
assert(ok == true, "Subproc.write 首次写入失败")
assert(S.read(base) == '{"ok":true,"v":1}', "Subproc.write 写入内容不完整")
assert(S.writeAtomic(base, '{"ok":true,"v":2}') == true, "writeAtomic 覆盖写入失败")
assert(S.read(base) == '{"ok":true,"v":2}', "writeAtomic 覆盖内容异常")
assert(S.write(base, "third") == true and S.read(base) == "third", "Subproc.write 覆盖已有文件失败")
local p = io.popen("ls " .. base .. ".tmp.* 2>/dev/null")
local left = p:read("*a") or ""
p:close()
assert(left:gsub("%s+", "") == "", "Subproc.write 残留临时文件: " .. left)
assert(S.write("/no_such_dir_xread_349/x", "x") == false, "Subproc.write 非法路径未返回 false")
os.remove(base)
print("subproc_atomic_write_unit=PASS")
LUA
( cd "$PLUGIN_SRC" && /opt/koreader/lib/koreader/luajit "$LTMP" ) || fail "Subproc 原子写入单测未通过"

case_finish