#!/bin/bash
# TC-71 下载/导出进度异常兜底（0.6.210 回归）
# 背景：下载轮询若中途抛异常，旧实现没有 finally，进度卡会永久压在屏幕上。
# 本用例做源码级守卫：轮询必须包 pcall，且异常分支必须 close 进度卡并回收子进程。
CASE_ID="71_progress_cleanup"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-71 下载/导出进度异常兜底"

# 0.7.2：下载链路整体搬到 xread/feature/cache/download.lua（feature_book_cache 只剩装配入口）
SRC="$PLUGIN_SRC/xread/feature/cache/download.lua"
[ -f "$SRC" ] || fail "找不到 cache/download.lua: $SRC"

/opt/koreader/lib/koreader/luajit -e "assert(loadfile('$SRC'))" || fail "cache/download.lua 语法错误"

python3 - "$SRC" <<'PY'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
needle = "local progress_ok, progress_err = Err.safe("
start = text.find(needle)
if start < 0:
    print("FAIL: 下载轮询没有 Err.safe 包裹")
    sys.exit(1)
show = text.rfind("ProgressToast.show(", 0, start)
if show < 0:
    print("FAIL: Err.safe 之前没有 ProgressToast.show")
    sys.exit(1)
tail = text[start:]
if "progress_err" not in tail:
    print("FAIL: 异常没有保留 err_id")
    sys.exit(1)
# 0.6.265（问题归档）：错误号只进日志的 [ERR] 行，弹窗不再把 E 号给用户看
if "tostring(progress_err)" not in tail:
    print("FAIL: err_id 没有进入日志")
    sys.exit(1)
if "readable_error(tostring(progress_err))" not in tail and "download progress error:" not in tail:
    print("FAIL: err_id 既没进日志行也没转可读文案")
    sys.exit(1)
if "if not progress_ok then" not in tail:
    print("FAIL: 缺少异常分支")
    sys.exit(1)
err = tail.find("if not progress_ok then")
before_err = tail[max(0, err - 300):err]
if "ProgressToast.close()" not in before_err:
    print("FAIL: Err.safe 结束后没有统一关闭进度卡")
    sys.exit(1)
finally_zone = tail[err:err + 1200]
if "reapSubProcess(pid, true)" not in finally_zone:
    print("FAIL: 异常分支没有回收子进程")
    sys.exit(1)
print("progress_cleanup_guard=1")
PY
[ "$?" -eq 0 ] || fail "下载进度异常兜底守卫未通过"

case_finish
