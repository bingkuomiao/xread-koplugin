#!/bin/bash
# TC-367 0.8.149 审查问题 1-13 修复契约（诊断脱敏 / 登录等待隔离 / 切源清理 / 空目录占位 / 原子写 / 进度串行 / 更新恢复 / 漫画完整性 / 跨作用域卡片 / 账号缓存 / 非原子写回退）
CASE_ID="367_08149_review_fixes_1to13"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-367 0.8.149 审查问题 1-13 修复契约"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(key): return C.read_text(key, plugin)

# 1) P0 诊断包脱敏：按 key 匹配，覆盖凭据/后端地址/上传凭据与 URL
di = read("core/diag")
assert "local function is_secret_key(key)" in di and "local function maskSettings(text)" in di, "诊断脱敏缺少 key 级脱敏实现"
for token in ("password = true", "passwd = true", "token = true", "accesstoken = true",
              "securekey = true", "userns = true", "diaguploadauth = true",
              "authorization = true", "cookie = true", "secret = true",
              "address = true", "backendaddress = true", "diaguploadurl = true",
              "k:find(\"token\", 1, true)", "Diag._maskSettings = maskSettings"):
    assert token in di, "诊断脱敏缺少覆盖项: " + token
assert "SECRET_PATTERNS" not in di, "诊断脱敏仍残留旧全局正则替换"

# 2) P1 登录弹窗/等待方隔离：单 waiter 取消句柄、只关自己的弹窗、失败提示判等待方为空
bk = read("net/backend")
for token in (
    "local cancel_handle = type(opts.cancel_handle) == \"table\" and opts.cancel_handle or nil",
    "if cancel_handle then cancel_handle.cancel = function() end end",
    "cancel_handle.cancel = function()",
    "if waiter.cancelled then return end",
    "if #list > 0 then",
):
    assert token in bk, "登录等待方隔离缺少: " + token
ob = read("session/open_book")
for token in (
    "local login_prompt = { box = nil, cancelled = false, handle = {} }",
    "local function detachLoginWaiter()",
    "login_prompt.handle.cancel",
    "cleanup_entry = L.add_cleanup(scope, function()",
    "cancel_handle = login_prompt.handle",
):
    assert token in ob, "开书登录弹窗隔离缺少: " + token
assert "SHARED.services.backend.cancelLogin(self)" not in ob, "开书仍会取消全局登录"
assert "MessageBox.close" not in ob, "开书仍会全局关闭弹窗"

# 3) P1 切书源：task/scope/open_gen 全链路收口与超时自动清理
ro = read("quick/reading_ops")
for token in (
    "local book_scope = LC and type(LC.current) == \"function\" and LC.current(\"book\") or WallClock.book_scope()",
    "local switch_task, finished, cleanup_entry, watch_key = nil, false, nil, nil",
    "if self._switch_inflight_key == switch_key then self._switch_inflight_key = nil end",
    "if switch_task then guard(function() switch_task.cancel() end) end",
    "ProgressToast.close_if(\"switch_source\")",
    "scope = book_scope, on_cancel = function() stop_switch(false) end,",
    "WallClock.key_for(self, \"switch_source.cancel_watch\")",
    "openAtChapter(self, found_book, new_chapters, new_index)",
):
    assert token in ro, "切书源收口缺少: " + token
assert "SHARED.services.open_chapter.openAtChapter(self, found_book, new_chapters, new_index)" in ro, "切源成功回调丢失精确开章调用"

# 4) P1 空目录占位：起始章固定 1，占位书不覆盖旧阅读进度
for token in (
    "local placeholder_only = not (list and #list > 0)",
    "book._xread_empty_catalog = true",
    "local st = placeholder_only and 1 or clamp_chapter(start)",
):
    assert token in ob, "空目录占位缺少: " + token
oc = read("session/open_chapter")
assert "if not book._xread_empty_catalog then" in oc, "空目录占位正文同步未跳过进度"
cl = read("quick/close")
assert 'if type(cur_book) == "table" and cur_book._xread_empty_catalog then return nil end' in cl, \
    "空目录占位关书仍提交占位进度"

# 5) P1 正文原子写 + 移除旧 raw_ok 死代码；同步上报走统一进度队列
assert "local html = table.concat(parts)" in oc and "D.LocalUtil.writeAtomicFile(path, html)" in oc, \
    "正文缓存未走原子写"
assert "raw_ok" not in oc, "open_chapter 仍残留 raw_ok 死代码"
for token in (
    "rc._commitReadProgress(self, {",
    "upload = true, reason = \"open_chapter\", after_upload = notify_order",
    "guard(function() if meta_cache:orderDirty() then meta_cache:notifyOrderDirty() end end)",
):
    assert token in oc, "开章同步上报缺少: " + token

# 6) P1 进度上传乱序：父进程单飞串行、仅保留最新 pending、auth epoch 变化取消在途
for token in (
    "local function progress_auth_epoch(self)",
    "local function progress_same_auth(self, epoch)",
    "local function stopActiveProgressUpload(self)",
    "LocalUtil.reapSubProcessAsync(active.pid, 0, true)",
    "local startProgressUpload",
    "startProgressUpload = function(self)",
    "if self._progress_upload_active then return true end",
    "api._queueProgressUpload = function(self, payload)",
    "local cur = self._progress_upload_pending",
    "self._progress_upload_pending = payload",
    "api._clearProgressUpload = function(self)",
    "local queued = api._queueProgressUpload(self, {",
):
    assert token in cl, "进度上传串行队列缺少: " + token
assert "if self._progress_commit_seq ~= commit_seq then return end" not in cl, "close 仍残留旧子进程 seq 检查"

# 7) P1 更新包：MD5 强制、路径/重复校验、三阶段安装、journal 恢复与启动调用
up = read("menus/updater_package")
for token in (
    "if path:find(\"[%z\\1-\\31]\") then return nil end",
    "更新包缺少 MD5 校验值，已拒绝安装",
    "更新包存在重复路径：",
    "function Updater:recoverInterruptedInstall()",
    "plugin_root=",
    "backup_dir=",
    "local jtmp = journal_path .. \".tmp\"",
    "function Updater:installArchive(archive_path, expected_name_version, on_progress)",
):
    assert token in up, "更新包完整性/恢复缺少: " + token
main = read("main")
assert "recoverInterruptedInstall()" in main and "U.setup{ paths = Paths }" in main, "启动未调用更新中断恢复"

# 8) P2 漫画 trim gate 残留：app scope + 回调查书 + fire 失败释放 pending
co = read("feature/cache/comic_open")
for token in (
    "local scope = Timer.app_scope() or Timer.book_scope()",
    "local cur_book = P.SHARED.session:get(\"book\")",
    "if cur_book and P.stem_of(cur_book) ~= stem then return end",
    "if not timer_key then gate.pending = false end",
):
    assert token in co, "漫画 trim gate 缺少: " + token

# 9) P2 搜索/进度卡跨作用域：home/book scope + keyed toast + on_close 取消任务
fh = read("feature/feature_home")
for token in (
    "local home_scope = LC and type(LC.current) == \"function\" and LC.current(\"home\")",
    "key = \"home_search\"",
    "on_close = function()",
    "ProgressToast.close_if(\"home_search\")",
    "cleanup_entry = LC.add_cleanup(home_scope, function()",
    "key = \"home_add\"",
    "ProgressToast.close_if(\"home_add\")",
    "add_cleanup = LC.add_cleanup(home_scope, function()",
):
    assert token in fh, "搜索/加书架跨作用域收口缺少: " + token
pt = read("panels/progress_toast")
for token in ("on_close = opts.on_close", "function M.owned_by(key)", "function M.aborted_for(key)",
              "toast.on_close"):
    assert token in pt, "ProgressToast key/on_close 能力缺少: " + token
assert "function M.close_if(key)" in pt, "ProgressToast 未导出 keyed 关闭接口"
sync_seg = ro[ro.index("function api.syncProgress(self)"):ro.index("local doSwitchBookSource")]
for token in ("local book_scope", "local function alive()", "finished = true",
              "cleanup_entry = LC.add_cleanup(book_scope, function()",
              "scope = book_scope or WallClock.app_scope()"):
    assert token in sync_seg, "syncProgress 跨作用域收口缺少: " + token

# 10) P2 漫画半包不得打开：identityGood 要求 .done 或 complete=1
ident_seg = co[co.index("local function identityGood(path)"):co.index("local function openIt()")]
assert "ComicCache.hasDone" in ident_seg and "tonumber(man.complete) == 1" in ident_seg, \
    "漫画身份校验仍放行半包"

# 11) P2 账号缓存隔离：清书架/章节/漫画/进度上传/取消预取
for token in (
    "ro._clearProgressUpload",
    "self.chapter_cache:clearAll()",
    "co.clearAllCache()",
    "cancelComicPrefetch",
):
    assert token in bk, "账号切换缓存隔离缺少: " + token
assert "function api.clearAllCache()" in co and "ComicCache.clearAll(Paths.bookDir())" in co, \
    "漫画缓存全清接口缺少"

# 12) P2 非原子写回退：atomic_write rename 失败直接清理返回，不截断旧文件
jc = read("data/json_cache")
aw = jc[jc.index("function M.atomic_write"):jc.index("function M.read_text")]
assert 'io.open(path, "w")' not in aw, "atomic_write 仍保留直接截断回退"
assert "probe(os.remove, tmp)\n    return nil" in aw, "atomic_write 失败未清理 tmp 并返回 nil"

# 13) 清单 lint 命令路径与实际仓库布局一致
doc = (plugin.parent / "doc" / "xread-koplugin-代码流程审查清单.md").read_text(encoding="utf-8")
assert "cd xread.koplugin && python3 tools/lint_xread.py" in doc, "审查清单 lint 命令路径未修正"
assert "python3 tools/lint_xread.py" in doc and "cd xread.koplugin && python3 tools/lint_xread.py" in doc

lj = "/opt/koreader/lib/koreader/luajit"
for key in ("core/diag", "net/backend", "session/open_book", "session/open_chapter",
            "quick/close", "quick/reading_ops", "panels/progress_toast",
            "feature/feature_home", "data/json_cache", "feature/cache/comic_open",
            "menus/updater_package", "main"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(key, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (key, p.stderr)

print("08149_review_fixes_1to13_static=PASS")
PY
[ "$?" -eq 0 ] || fail "0.8.149 审查问题 1-13 修复静态契约未通过"

LUA_TEST="/tmp/xread_08149_review_unit.lua"
cat > "$LUA_TEST" <<'LUA'
package.path = "./?.lua;" .. package.path
package.loaded["logger"] = { info=function() end, warn=function() end, dbg=function() end, err=function() end }
package.loaded["gettext"] = function(s) return s end
package.loaded["libs/libkoreader-lfs"] = {}

local ok_diag, Diag = pcall(require, "xread.core.diag")
assert(ok_diag and type(Diag) == "table", "diag 模块加载失败: " .. tostring(Diag))
local raw = table.concat({
    "xread = {",
    '  ["address"] = "http://192.168.1.2:9999",',
    '  ["username"] = "alice",',
    '  ["password"] = "pw-secret",',
    '  ["diag_upload_auth"] = "user:pass",',
    '  ["secureKey"] = "sk-123",',
    '  ["userNS"] = "ns-abc",',
    '  backendAddress = "http://backend.local",',
    '  sync_token = "tok-xyz",',
    '  cookie = "sid=1",',
    '  ["diag_upload_url"] = "http://diag.local/put",',
    '  normal = "keep-me",',
    '  nested = { password = "pw-nested", user = "bob" },',
    "}",
}, "\n")
local masked = Diag._maskSettings(raw)
assert(masked:find("keep-me", 1, true), "诊断脱敏误伤普通设置")
assert(masked:find("alice", 1, true) and masked:find("bob", 1, true), "诊断脱敏误伤用户名")
for _, secret in ipairs({ "192.168.1.2", "pw-secret", "user:pass", "sk-123", "ns-abc",
                         "backend.local", "tok-xyz", "sid=1", "diag.local", "pw-nested" }) do
    assert(not masked:find(secret, 1, true), "诊断脱敏未覆盖: " .. secret)
end

local JC = require("xread.data.json_cache")
local p = "/tmp/xread_08149_atomic_" .. tostring(os.time()) .. ".txt"
local f = assert(io.open(p, "w")); f:write("old-good"); f:close()
local real_rename = os.rename
os.rename = function() return nil, "simulated rename failure" end
local ret = JC.atomic_write(p, "new-content")
os.rename = real_rename
assert(ret == nil, "atomic_write rename 失败应返回 nil")
local rf = assert(io.open(p, "r")); local content = rf:read("*a"); rf:close()
os.remove(p)
assert(content == "old-good", "atomic_write 失败不得截断旧文件，实际=" .. tostring(content))
print("08149_review_unit=PASS")
LUA
( cd "$PLUGIN_SRC" && /opt/koreader/lib/koreader/luajit "$LUA_TEST" ) || fail "0.8.149 审查修复纯 Lua 单测未通过"
rm -f "$LUA_TEST"

case_finish
