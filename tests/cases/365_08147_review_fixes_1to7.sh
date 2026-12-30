#!/bin/bash
# TC-365 0.8.147 审查问题 1-7 修复契约（首页同首书刷新/简繁相对页/子进程退出/毫秒时间/云进度隔离/切号失败清书架/无时间戳不覆盖云端）
CASE_ID="365_08147_review_fixes_1to7"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-365 0.8.147 审查问题 1-7 修复契约"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(key): return C.read_text(key, plugin)

# 1) 同一本书仍在首页首项时，进度变化也能判定首页快照过期
hs = read("home/home_screen")
assert "local function _progress_sig(b)" in hs, "缺少首页进度签名函数"
for token in ("durChapterIndex", "durChapterTime", "durChapterNo", "durChapterNoAt", "totalChapterNum"):
    assert token in hs, "首页进度签名缺少字段: " + token
seg = hs[hs.index("api.isHomeStale = function"):hs.index("api.refreshHomeInPlace = function")]
assert "cur_hero and snap_hero and _progress_sig(cur_hero) ~= _progress_sig(snap_hero)" in seg, \
    "Hero 同书进度变化未判定为 stale"
assert "if cu ~= su then return true end" in seg and "_progress_sig(cur) ~= _progress_sig(snap_raw)" in seg, \
    "首页书架列表未比较 URL 与每本书进度签名"
assert "BookFilter.filterReadable(books)" in seg, "首页 stale 比较未过滤不可读书籍"

# 2) 简繁切换按新文档首章起点恢复章内相对页，并先原子写成功再更新 doc_first/doc_last/txt_size
lu = read("core/local_util")
assert "local function chapterStartPage(ui, chapters, index)" in lu, "缺少 chapterStartPage"
assert "M.chapterStartPage = chapterStartPage" in lu, "chapterStartPage 未导出"
assert "local function hotReload(ui, path, on_ok, opts)" in lu, "hotReload 缺少 opts 参数"
assert "opts.resume_rel" in lu and "local target_page = resume_page" in lu, "hotReload 未支持章内相对页恢复"
assert "local new_start = 1" in lu and "target_page = new_start + resume_rel - 1" in lu, \
    "hotReload 未按新 TOC 首项页 + 章内相对页计算目标页"
fbs = read("feature/feature_book_settings")
assert 'local LocalUtil = env.LocalUtil' in fbs, "简繁重写应经 env.LocalUtil 注入，避免新增内部 require 边"
rseg = fbs[fbs.index("function api.rewriteZhConvertNow"):]
assert "LocalUtil.chapterStartPage(ui, chapters, index)" in rseg, "简繁重写未计算当前章起始页"
assert "LocalUtil.writeAtomicFile(txt_path, table.concat(parts))" in rseg, "简繁重写未使用原子写入"
assert rseg.index("LocalUtil.writeAtomicFile") < rseg.index('SHARED.session:set("doc_first", index)'), \
    "简繁重写先更新 doc_first 后写文件，失败会污染状态"
for token in ('SHARED.session:set("doc_first", index)', 'SHARED.session:set("doc_last", new_last)',
              'SHARED.session:set("txt_size", fileSize(txt_path))', 'resume_rel = resume_rel'):
    assert token in rseg, "简繁重写收口缺少: " + token
assert "SHARED.services.lifecycle.next_tick" in rseg

# 3) 整本缓存/整书下载循环必须检测子进程异常退出，不能只等 deadline
co = read("feature/cache/cache_ops")
cseg = co[co.index("local last_cached, last_t = -1, 0"):co.index("ProgressToast.close()", co.index("local last_cached, last_t = -1, 0"))]
for token in ("local done_seen = false", "local child_exited = false",
              "ffiutil.isSubProcessDone(pid, false)", "if state == \"end\" then done_seen = true; break end",
              "if not alive then child_exited = true; break end"):
    assert token in cseg, "整本缓存轮询缺少子进程退出检测: " + token
assert "reapSubProcess(pid, user_aborted or timed_out or not progress_ok)" in co, "整本缓存未按超时/异常收口子进程"
assert 'elseif not done_seen then' in co and '缓存进程异常退出' in co, "整本缓存异常退出缺少用户可见失败提示"
dl = read("feature/cache/download")
dseg = dl[dl.index("local last_done, last_t = init_done, 0"):dl.index("reapSubProcess(pid, user_aborted or timed_out)", dl.index("local last_done, last_t = init_done, 0"))]
for token in ("local done_seen = false", "local child_exited = false",
              "if state == \"end\" then done_seen = true; break end",
              "if not alive then child_exited = true; break end"):
    assert token in dseg, "整书下载轮询缺少子进程退出检测: " + token
assert "reapSubProcess(pid, user_aborted or timed_out)" in dl, "整书下载未按超时/异常收口子进程"

# 4) Hero 阅读时间毫秒归一化后再传 os.date
hi = read("home/hero_info")
assert "local read_time = tonumber(hero_book.durChapterTime) or 0" in hi
assert "local read_sec = read_time > 0 and math.floor(read_time / (read_time >= 1e12 and 1000 or 1)) or 0" in hi, \
    "Hero 缺少毫秒/秒归一化"
for line in ('if read_sec > 0 then', 'local hour = os.date("%H:%M", read_sec)',
             'os.date("%Y%m%d", read_sec) == today', 'os.date("%m月%d日 ", read_sec)'):
    assert line in hi, "Hero os.date 仍使用未归一化时间: " + line
assert 'os.date("%H:%M", read_time)' not in hi and 'os.date("%Y%m%d", read_time)' not in hi, \
    "Hero 仍有把毫秒直接传给 os.date 的路径"

# 5) 云进度缓存按账号/代次/地址隔离，失效时终止并清理 pending
ob = read("session/open_book")
assert "local CLOUD_PROGRESS = { at = 0, map = nil, pending = nil, tag = nil }" in ob
assert "local function cloud_auth_tag(plugin)" in ob
assert "local epoch = B and type(B.currentAuthEpoch) == \"function\" and B.currentAuthEpoch(plugin) or 0" in ob
assert "tostring(c and c.address or \"\")" in ob and "tostring(c and c.username or \"\")" in ob, \
    "云进度 tag 缺少账号/地址维度"
assert "local same_auth = pending.tag ~= nil and pending.tag == cloud_auth_tag(plugin)" in ob, \
    "云进度完成回调未校验账号代次"
assert "local function clearCloudProgress(plugin, reason)" in ob and "api.clearCloudProgress = function(self, reason) clearCloudProgress(self, reason) end" in ob, \
    "缺少云进度清理入口"
clear_seg = ob[ob.index("local function clearCloudProgress"):ob.index("local function cloudFinishPending")]
assert "CLOUD_PROGRESS.at, CLOUD_PROGRESS.map, CLOUD_PROGRESS.tag = 0, nil, nil" in clear_seg
assert "ffiutil.terminateSubProcess" in clear_seg and "cloudResolveWaiters(pend, nil)" in clear_seg, \
    "云进度失效未终止子进程/唤醒等待者"
assert "and (os.time() - CLOUD_PROGRESS.at) < CLOUD_TTL_S then cb(cloudIndexFor(CLOUD_PROGRESS.map, url))" not in ob, \
    "awaitCloudChapterIndex 读取缓存未校验 tag"
assert "if CLOUD_PROGRESS.map and CLOUD_PROGRESS.tag == tag" in ob
assert "cloudIndexFor(map, url)" in ob
be = read("net/backend")
reset_seg = be[be.index("local function reset_account_cache"):be.index("local function clear_old_shelf_on_fail")]
assert "ob.clearCloudProgress(self, \"account_reset\")" in reset_seg, "账号缓存重置未清理云进度缓存"

# 6) 切号/改地址后登录失败也必须清理旧账号书架缓存并回到空首页
assert "local function clear_old_shelf_on_fail(self, shelf_needs_clear, shared)" in be
clearseg = be[be.index("local function clear_old_shelf_on_fail"):be.index("local M, Repaint, ProgressToast")]
assert "if not shelf_needs_clear then return end" in clearseg
assert "reset_account_cache(self, shared)" in clearseg
assert "home.showEmptyHome(self)" in clearseg
login_fail = be[be.index("local function on_login(ok, data_or_err)"):be.index('local data = type(data_or_err) == "table"', be.index("local function on_login(ok, data_or_err)"))]
assert 'if err_s == "已取消登录" then clearSwitching("scope_cancelled") return end' in login_fail
assert "clear_old_shelf_on_fail(self, shelf_needs_clear, SHARED)" in login_fail, \
    "登录失败分支未清理旧账号书架缓存"
assert login_fail.index("clear_old_shelf_on_fail") < login_fail.index("if login_error_is_auth_failure"), \
    "旧书架清理晚于失败分支收口"

# 7) 本地无时间戳而云端有时间戳时，不能用本地更大章号覆盖云端较新进度
sny = read("feature/home_sync")
s = sny[sny.index("local function syncProgressAsync"):sny.index("return { ok = true, remote = remote", sny.index("local function syncProgressAsync"))]
assert "elseif lt > 0 then" in s and "newer = true" in s
assert "elseif rt > 0 then" in s and "newer = false" in s and "skipped_old = skipped_old + 1" in s, \
    "本地无时间戳覆盖云端有时间的分支未拦截"
assert "if newer and rt > 0 and (lt <= 0 or lt < rt) then" in s, "缺少无时间戳/旧时间戳防御性拦截"
assert s.index("elseif rt > 0 then") < s.index("else\n                    newer = li > ri"), \
    "双方都无时间戳才应比较章号"

lj = "/opt/koreader/lib/koreader/luajit"
for key in ("home/home_screen", "core/local_util", "feature/feature_book_settings",
            "feature/cache/cache_ops", "feature/cache/download", "home/hero_info",
            "session/open_book", "net/backend", "feature/home_sync"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(key, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (key, p.stderr)

print("08147_review_fixes_1to7=PASS")
PY
[ "$?" -eq 0 ] || fail "0.8.147 审查问题 1-7 修复静态契约未通过"

# 纯 Lua 单测：首页进度签名对同首书进度变化、无时间戳覆盖规则的可执行验证
LUA_TEST="/tmp/xread_08147_review_test.lua"
cat > "$LUA_TEST" <<'LUA'
-- 1) 验证 Hero 毫秒归一化逻辑（独立复算，与源码一致）
local function read_sec(t)
    local read_time = tonumber(t) or 0
    return read_time > 0 and math.floor(read_time / (read_time >= 1e12 and 1000 or 1)) or 0
end
assert(read_sec(1760000000) == 1760000000, "秒时间戳被误缩放")
assert(read_sec(1760000000123) == 1760000000, "毫秒时间戳未归一化到秒")
assert(read_sec(0) == 0)
print("08147_hero_time_unit=1")

-- 2) 验证本地无时间戳 + 云端有时间戳且章号更大时不应出栈（与 home_sync 分支等价）
local function decide(li, lt, ri, rt)
    local newer = li ~= nil and (ri == nil or li > ri)
    if li ~= nil and ri ~= nil then
        if lt > 0 and rt > 0 then
            newer = (lt > rt) or (lt == rt and li > ri)
        elseif lt > 0 then
            newer = true
        elseif rt > 0 then
            newer = false
        else
            newer = li > ri
        end
    end
    return newer
end
assert(decide(10, 0, 5, 1760000000000) == false, "本地无时间戳覆盖了云端较新进度")
assert(decide(10, 1760000000000, 5, 0) == true, "本地有时间戳应可推进")
assert(decide(10, 0, 5, 0) == true, "双方无时间戳可按章号比较")
assert(decide(10, 1760000000000, 12, 1760000000000) == false, "同时间戳旧章号不应推进")
print("08147_sync_progress_order=1")
LUA
/opt/koreader/lib/koreader/luajit "$LUA_TEST" || fail "0.8.147 修复纯 Lua 单测未通过"
[ -f "$LUA_TEST" ] && rm -f "$LUA_TEST"

case_finish
