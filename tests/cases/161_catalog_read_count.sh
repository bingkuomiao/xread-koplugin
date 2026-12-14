#!/bin/bash
# TC-161 目录左栏「已读 N/M」的章号口径（0.6.292 → 0.6.297）
#
# 0.6.292：真机读到第 43 话，左栏写「已读 42/795」——dur_index 是 0-based 下标，
#          显示时直出 dur 少一章，改成 dur + 1。
# 0.6.297：《姻缘宝典》读到第194话，左栏写「已读 196/458」。dur + 1 只是把「下标」
#          还原成「第几条」，而目录里夹着 5 条无编号条目（停更通知/小剧场/请假条…），
#          列表第几条 ≠ 标题里的第几话。现在统一走 CatalogView.chapterPos：
#          N 取标题编号、M 取最后一话的编号，与页尾/菜单栏完全同源。
#
# 判据（静态契约；数字口径由 TC-165 真数据单测兜底）：
#   1) 左栏 N/M 都来自 chapterPos，不再直出下标；
#   2) 「在读」高亮仍用 0-based 的 dur（(bi - 1 == dur)），不能被污染。
CASE_ID="161_catalog_read_count"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-161 目录已读章号口径"

out=$(python3 - "$PLUGIN_SRC/xread/book/catalog_view.lua" <<'PY'
import re, sys
s = open(sys.argv[1], encoding="utf-8").read()

def bad(msg):
    print("FAIL " + msg)
    sys.exit(0)

if "CatalogView.chapterPos(chapters, dur + 1, total)" not in s:
    bad("左栏「已读 N/M」没走 chapterPos（下标 ≠ 章号）")

m = re.search(r'text = T\(_\(\"已读 %1/%2\"\), tostring\(([a-z_]+)\), tostring\(([a-z_]+)\)\)', s)
if not m:
    bad("找不到「已读 %1/%2」的文本行")
if m.group(1) != "dur_read":
    bad("「已读 N/M」的 N 用的是 %s，应为 dur_read（chapterPos 的第一个返回值）" % m.group(1))
if m.group(2) != "dur_total":
    bad("「已读 N/M」的 M 用的是 %s，应为 dur_total（chapterPos 的第二个返回值）" % m.group(2))

if "is_current = (bi - 1 == dur)" not in s:
    bad("「在读」高亮的 0-based 判定被改动（行位置必须继续用 dur）")

if re.search(r"tostring\(total\)\)", s) and "已读 %1/%2" in s:
    bad("「已读」分母仍直接上屏后端 total（应取最后一话编号）")

if re.search(r"local dur_read = dur \+ 1\b", s):
    bad("仍残留 dur_read = dur + 1 的下标口径")

print("OK 已读 N/M 走 chapterPos、分母取最后一话编号、在读高亮保持 0-based")
PY
)

log "  $out"
case "$out" in
    OK*) : ;;
    *)   fail "${out#FAIL }" ;;
esac

case_finish
