#!/bin/bash
# TC-38 一键诊断包（0.6.205 日志-4）
# 断言：点「导出」后生成 xread-diag-*.zip，内含 info/settings/log/meta 四类条目，
# 且 settings 快照里的 token 已脱敏。
CASE_ID="38_diag_export"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-38 一键诊断包"

emu_start "home" "diag_export"
emu_wait_mark "flow=diag_export done" 240
emu_wait_mark "diag_export path=" 180
emu_settle 3
assert_no_fatal

zip=$(ls -t /root/.config/koreader/xread/diag/xread-diag-*.zip /root/.config/koreader/xread-diag/xread-diag-*.zip 2>/dev/null | head -1)
if [ -z "$zip" ]; then fail "没有生成 xread-diag-*.zip"; fi
log "  zip=$zip ($(stat -c%s "$zip") bytes)"

out=$(python3 - "$zip" <<'PY'
import sys, zipfile
import xread_contract as C
p = sys.argv[1]
try:
    z = zipfile.ZipFile(p)
except Exception as e:
    print("verdict=FAIL bad_zip=%s" % e); sys.exit()
bad = z.testzip()
names = z.namelist()
meta_name = "meta/" + C.resolve_rel("_meta")
ok = (bad is None and "info.txt" in names and "settings/xread.lua" in names
      and any(n.startswith("log/xread_debug") for n in names)
      and meta_name in names)
info = z.read("info.txt").decode("utf-8", "replace") if "info.txt" in names else ""
ver = [l for l in info.splitlines() if l.startswith("version=")]
st = z.read("settings/xread.lua").decode("utf-8", "replace") if "settings/xread.lua" in names else ""
masked = '***' in st or 'token' not in st
print("entries=%d info=%s masked=%s" % (len(names), ver[0] if ver else "none", masked))
print("verdict=%s" % ("PASS" if ok and masked else "FAIL"))
PY
)
log "  $out"
echo "$out" | grep -q 'verdict=PASS' || fail "诊断包内容不完整或未脱敏"

case_finish
emu_stop
