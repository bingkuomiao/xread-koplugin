#!/bin/bash
# TC-102 诊断包字段完整性（0.6.223）
# 背景：用户导出的 xread-diag-20261207-144558.zip 里 info.txt 是 version=?/mode=?/
#       screen=0x0/pluginRoot=.，meta/_meta.lua 与 log.1 都是 0 字节。zip 结构没坏，
#       坏在导出器：用了 SHARED.runtime:get("plugin").path 和全局 Screen，拿不到插件根与屏幕。
# 验收：真实点「导出」后，info 的 version/fullname/model/koreader/screen/pluginRoot
#       必须有效；meta 非空；log.1 不能是 0 字节（没有轮转文件时要有占位说明）。
CASE_ID="102_diag_completeness"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-102 诊断包字段完整性"

emu_start "home" "diag_export"
emu_wait_mark "flow=diag_export done" 240
emu_wait_mark "diag_export path=" 180
emu_settle 2
assert_no_fatal

zip=$(ls -t /root/.config/koreader/xread/diag/xread-diag-*.zip /root/.config/koreader/xread-diag/xread-diag-*.zip 2>/dev/null | head -1)
[ -n "$zip" ] || fail "没有生成 xread-diag-*.zip"
log "  zip=$zip ($(stat -c%s "$zip" 2>/dev/null || echo 0) bytes)"

out=$(python3 - "$zip" <<'PY'
import sys, zipfile
import xread_contract as C
p = sys.argv[1]
z = zipfile.ZipFile(p)
names = z.namelist()
bad = z.testzip()
info = z.read("info.txt").decode("utf-8", "replace") if "info.txt" in names else ""
meta_name = "meta/" + C.resolve_rel("_meta")
meta = z.read(meta_name) if meta_name in names else b""
log1 = z.read("log/xread_debug.log.1") if "log/xread_debug.log.1" in names else b""
fields = {}
for line in info.splitlines():
    if "=" in line:
        k, v = line.split("=", 1)
        fields[k] = v
problems = []
if bad is not None:
    problems.append("crc=%s" % bad)
if fields.get("version") in (None, "", "?"):
    problems.append("version=%s" % fields.get("version"))
if fields.get("runtime_version") in (None, "", "?"):
    problems.append("runtime_version=%s" % fields.get("runtime_version"))
if fields.get("fullname") in (None, "", "?"):
    problems.append("fullname=%s" % fields.get("fullname"))
if fields.get("model") in (None, "", "?"):
    problems.append("model=%s" % fields.get("model"))
if fields.get("koreader") in (None, "", "?"):
    problems.append("koreader=%s" % fields.get("koreader"))
if fields.get("screen") in (None, "", "0x0"):
    problems.append("screen=%s" % fields.get("screen"))
if fields.get("pluginRoot") in (None, "", "."):
    problems.append("pluginRoot=%s" % fields.get("pluginRoot"))
if len(meta.strip()) == 0:
    problems.append("meta_empty")
if len(log1) == 0:
    problems.append("log1_empty")
print("entries=%d version=%s runtime_version=%s model=%s koreader=%s screen=%s root=%s meta=%dB log1=%dB"
      % (len(names), fields.get("version"), fields.get("runtime_version"), fields.get("model"), fields.get("koreader"),
         fields.get("screen"), fields.get("pluginRoot"), len(meta), len(log1)))
print("verdict=%s%s" % ("PASS" if not problems else "FAIL",
                        "" if not problems else " problems=" + ",".join(problems)))
PY
)
log "  $out"
echo "$out" | grep -q 'verdict=PASS' || fail "诊断包字段仍有残缺: $(echo "$out" | tail -1)"

case_finish
emu_stop
