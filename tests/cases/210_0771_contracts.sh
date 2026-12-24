#!/bin/bash
# TC-210 0.7.71 Wi-Fi 信息卡细化契约
# ① 去掉「网络信息」分组小标题，保留标题与卡片呼吸位；
# ② 网络名称取值加粗（value_bold）；
# ③ 左侧标签统一四汉字：网络名称 / 连接状态 / 网络接口 / 网络地址 / 物理地址。
CASE_ID="210_0771_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-210 0.7.71 网络信息卡细化契约"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

wifi = read("panels/wifi_info")
assert 'title = _("网络信息")' not in wifi, "仍保留「网络信息」分组小标题"
assert "groups = {\n            { rows = rows },\n        }" in wifi, "Wi-Fi 分组未改为无标题卡片"
assert '{ label = _("网络名称"), value = name, value_bold = true }' in wifi, "网络名称取值未加粗"
for label in ("网络名称", "连接状态", "网络接口", "网络地址", "物理地址"):
    assert '_("%s")' % label in wifi, "缺少四字标签：%s" % label
for old in ('_("状态")', '_("接口")', '_("IP 地址")', '_("MAC 地址")'):
    assert old not in wifi, "仍残留旧标签：%s" % old
assert wifi.count("value_bold = true") == 1, "加粗仅应作用于网络名称取值"

ip = read("panels/info_panel")
assert "VerticalSpan:new{ width = Screen:scaleBySize(12) }" in ip, "无分组标题时缺少呼吸位"
assert "无分组标题" in ip, "InfoPanel 缺少无标题分支注释"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("panels/wifi_info", "panels/info_panel"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, root)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)

print("0771_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.71 契约未通过"

case_finish
