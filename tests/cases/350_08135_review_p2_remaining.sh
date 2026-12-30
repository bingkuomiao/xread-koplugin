#!/bin/bash
# TC-350 0.8.134 代码审查其余项修复验收
# 覆盖：关于页 auth 代次守卫、占位页/后续回调按书标识比较、手动同步进度异步反馈、
# 书架/目录 memo 文件指纹（mtime+size+ino+change）、reapSubProcess 不再主线程 sleep、
# 关书日志 read 时长、order_dirty 通知接线。
CASE_ID="350_08135_review_p2_remaining"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-350 0.8.134 审查其余项修复"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
import xread_contract as C
plugin = Path(sys.argv[1])

def rd(key):
    return C.read_text(key, plugin)

# 1) 关于页：后端版本请求绑定 auth 代次，切换账号/重新登录时丢弃旧结果并重拉
ua = rd("menus/update_about")
assert "Backend.currentAuthEpoch(self)" in ua, "关于页未记录请求时的 auth 代次"
assert "Backend.isAuthEpoch(self, auth_epoch)" in ua, "关于页回调未校验 auth 代次"
assert "self._about_server_fetch_owner" in ua, "关于页旧请求未按 owner 防止覆盖新请求"
assert 'Timer.after("menu.update.about_auth_retry"' in ua, "关于页代次变化后未重新拉取后端版本"
assert "if not epoch_ok() then retry_if_stale() return end" in ua, "关于页 finishFetch/startFetch 未处理代次变化"

# 2) 占位页与 after_open 不再按 book 表引用判断同一本书
oc = rd("session/open_chapter")
assert "local function sameBook(a, b)" in oc, "open_chapter 缺少按 bookUrl/name 比较同一本书"
assert 'SHARED.session:get("book") ~= book' not in oc, "open_chapter 仍按表引用比较 book"
assert 'not sameBook(SHARED.session:get("book"), book)' in oc, "占位页/after_open 未改为同一本书标识比较"

# 3) 手动同步进度：后台任务带成功/失败反馈，移除无 fork 主线程同步回退
ro = rd("quick/reading_ops")
seg = ro[ro.index("function api.syncProgress(self)"):]
seg = seg[:seg.index("local doSwitchBookSource")]
assert 'Backend.clientTask(self, "reading.sync"' in seg, "手动同步未走 Subproc.clientTask 后台任务"
assert "spawnNetTask" not in seg, "手动同步仍残留 spawnNetTask"
assert "if not forked" not in seg, "手动同步仍保留无 fork 同步回退"
assert "client:saveBookProgress" not in seg, "手动同步仍残留主线程同步 saveBookProgress"
assert "c:saveBookProgress(book, zero)" in seg, "手动同步子进程未调用 saveBookProgress"
assert '"进度已同步"' in seg and '"进度同步失败"' in seg, "手动同步缺少完成/失败反馈"

# 4) 书架/目录 memo 指纹覆盖同秒写入与父进程旧 memo
jc = rd("data/json_cache")
assert "function M.fingerprint(path)" in jc, "json_cache 缺少文件指纹函数"
assert "tonumber(attr.size) or 0" in jc and "tonumber(attr.ino) or 0" in jc and "tonumber(attr.change) or 0" in jc, \
    "json_cache 指纹未包含 size/ino/change"
mo = rd("cache/meta_cache")
assert "local fileFp = JC.fingerprint" in mo, "meta_cache 未接入文件指纹"
assert "memo.fp == fp" in mo, "getShelf memo 未校验指纹"
assert "fp == memo_fp" in mo, "getChapters memo 未校验指纹"
assert 'self._chapters_memo_meta[path] = { time = tonumber(time) or 0, fp = fp or "" }' in mo, \
    "目录 memo 未保存指纹"
assert "if ok then self:notifyOrderDirty() end" in mo, "markOrderDirty 未触发排序通知"

# 5) 关书回收子进程不再在主线程 sleep 最多 2 秒
lu = rd("core/local_util")
assert "for _ = 1, 40 do" not in lu, "reapSubProcess 仍在主线程循环 sleep 等待"
assert "ffiutil.sleep(0.05)" not in lu, "reapSubProcess 仍残留主线程 sleep"
assert "reapSubProcessAsync(pid, 0, kill_first and true or nil)" in lu, "reapSubProcess 未转交异步回收"
assert "local function reapSubProcessAsync(pid, tries, kill_first)" in lu, "reapSubProcessAsync 未支持先杀后回收"

# 6) 关书日志 read 时长不再因 read_start 提前清空而永远 0s
cl = rd("quick/close")
assert "local read_elapsed = 0" in cl, "close 未保存本次阅读时长"
assert "tostring(read_elapsed)" in cl, "close_book 日志未使用保存的阅读时长"
assert 'SHARED.session:get("read_start") and (os.time() - SHARED.session:get("read_start"))' not in cl, \
    "close_book 日志仍从已清空的 read_start 计算时长"
print("review_p2_remaining_contracts=1")
PY

LTMP="$(mktemp /tmp/xread_review_p2_remaining.XXXXXX.lua)"
trap 'rm -f "$LTMP"' EXIT
cat >"$LTMP" <<'LUA'
package.path = "./?.lua;" .. package.path
package.loaded["xread.core.err"] = {
    scope = function()
        return {
            safe = function(fn, ...)
                local ok, a, b = pcall(fn, ...)
                if ok then return true, a, b end
                return false, nil, a
            end,
            probe = function(fn, ...)
                local ok, a = pcall(fn, ...)
                if ok then return true, a end
                return false, nil, a
            end,
        }
    end,
    probe = function(_, _, fn, ...)
        local ok, a = pcall(fn, ...)
        if ok then return true, a end
        return false, nil, a
    end,
}
local attrs = { modification = 100, size = 10, ino = 1, change = 100 }
local lfsmock = { attributes = function() return attrs end }
package.loaded["libs/libkoreader-lfs"] = lfsmock
local JC = require("xread.data.json_cache")
local a = JC.fingerprint("x")
assert(type(a) == "string", "fingerprint 未返回字符串")
assert(a:find("100:10:1:100", 1, true), "fingerprint 内容异常: " .. tostring(a))
attrs.size = 11
assert(JC.fingerprint("x") ~= a, "同秒同 mtime 大小变化未改变指纹")
local b = JC.fingerprint("x")
attrs.ino = 2
assert(JC.fingerprint("x") ~= b, "同秒同大小 inode 替换未改变指纹")
local c = JC.fingerprint("x")
attrs.change = 101
assert(JC.fingerprint("x") ~= c, "同秒同大小 ctime 变化未改变指纹")
lfsmock.attributes = function() return nil end
assert(JC.fingerprint("missing") == nil, "文件不存在时 fingerprint 应返回 nil")
print("json_cache_fingerprint_unit=PASS")
LUA
( cd "$PLUGIN_SRC" && /opt/koreader/lib/koreader/luajit "$LTMP" ) || fail "json_cache 指纹单测未通过"

case_finish