#!/bin/bash
# TC-109 0.6.226 界面整改契约
# 钉住本轮用户明确要求：
#   1) 「更多」列表改成设置页样式：左侧图标 + 右侧箭头；
#   2) 「测试管理」面板高度按内容收紧，不再强制 56% 屏高导致下方大块留白。
CASE_ID="109_ui_226_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-109 0.6.226 更多图标与测试管理高度"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os
plugin = os.environ["PLUGIN_SRC"]
def read(rel):
    return open(os.path.join(plugin, rel), encoding="utf-8").read()

meta = read("_meta.lua")
ver = meta.split('version = "')[1].split('"')[0]
assert tuple(int(x) for x in ver.split(".")) >= (0, 6, 226), f"版本号低于 0.6.226：{ver}"

more = read("xread/menus/more.lua")
for key, icon in (
    ("系统管理", "ko-reader"),
    ("插件管理", "puzzle"),
    ("缓存管理", "cache"),
    ("测试管理", "diagnostics"),
    ("关于本机", "info"),
):
    assert f'label = _("{key}")' in more, f"更多面板缺少 {key}"
    assert f'icon = "{icon}"' in more, f"{key} 未配置左侧图标 {icon}"
assert more.count("chevron = true") >= 5, "更多面板未给每一行配置右侧箭头"

panel = read("xread/panels/more_panel.lua")
assert 'require("xread.uikit.icon_registry")' in panel, "更多面板未接入图标库"
assert "chevron-right" in panel, "更多面板未绘制右侧箭头"
assert "self.chevron" in panel, "更多面板行未支持 chevron 开关"

test = read("xread/menus/test.lua")
# 0.6.227 起测试管理面板改走 menu_builder 的 card_panel，用 gap_bottom=0 按内容收紧
assert "MB.card_panel{" in test, "测试管理面板未走 card_panel 骨架"
assert "gap_bottom = 0" in test, "测试管理面板底部仍留固定空隙"
assert "sh * 0.56" not in test and "sh * 0.6" not in test, "测试管理仍强制按屏高比例撑高"
print("ui_226_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.6.226 界面契约未通过"

for f in xread/panels/more_panel.lua xread/menus/more.lua xread/menus/test.lua; do
    out=$(/opt/koreader/lib/koreader/luajit -e "local fn,e=loadfile([[$PLUGIN_SRC/$f]]); print(fn and 'OK' or e)" 2>&1)
    [ "$out" = "OK" ] || fail "$f: $out"
done

case_finish
