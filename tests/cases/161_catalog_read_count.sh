#!/bin/bash
# TC-160 目录左栏「已读 N/M」的章号口径（0.6.292）
#
# 背景：真机读到第 43 话，目录左栏写「已读 42/795」。
#   根因：dur_index 是后端 0-based 下标（第 1 章 = 0），显示时直接 tostring(dur)，
#         整体少一章；首页「已读 · 第 N 章」早就是 dur + 1，两处口径不一致。
# 判据（静态契约；渲染侧由 TC-04 截图复核：第 1 章在读时必须写「已读 1/40」）：
#   1) catalog_view 有 dur_read = dur + 1；
#   2) 「已读 %1/%2」的第一参是 dur_read，不是 dur；
#   3) 「在读」高亮仍用 0-based 的 dur（(bi - 1 == dur)），不能被 +1 污染。
CASE_ID="160_catalog_read_count"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-160 目录已读章号 +1 口径"

out=$(python3 - "$PLUGIN_SRC/xread/catalog_view.lua" <<'PY'
import re, sys
s = open(sys.argv[1], encoding="utf-8").read()

def bad(msg):
    print("FAIL " + msg)
    sys.exit(0)

if "local dur_read = dur + 1" not in s:
    bad("catalog_view 缺少 dur_read = dur + 1（已读章号会退回少一章）")

m = re.search(r'text = T\(_\(\"已读 %1/%2\"\), tostring\(([a-z_]+)\)', s)
if not m:
    bad("找不到「已读 %1/%2」的文本行")
if m.group(1) != "dur_read":
    bad("「已读 N/M」的 N 用的是 %s，应为 dur_read" % m.group(1))

if "is_current = (bi - 1 == dur)" not in s:
    bad("「在读」高亮的 0-based 判定被改动（检查是否把 dur 换成了 dur_read）")

if re.search(r"tostring\(dur\)", s):
    bad("仍有 tostring(dur) 直接上屏（会少一章）")

print("OK 已读章号 +1、在读高亮保持 0-based")
PY
)

log "  $out"
case "$out" in
    OK*) : ;;
    *)   fail "${out#FAIL }" ;;
esac

case_finish
