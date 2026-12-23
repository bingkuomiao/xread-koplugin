#!/bin/bash
# TC-112 0.6.228 菜单贴边与更多设置契约
# 钉住用户本轮要求：
#   1) 缓存/测试管理无外框、贴边；
#   2) 加载管理、更多里的关于本机与缓存/测试统一贴边；
#   3) KOReader 主菜单里的关于本机仍居中；
#   4) 更多标题改为「更多设置」，去掉底部提示与大片留白。
CASE_ID="112_ui_228_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-112 0.6.228 菜单贴边与更多设置"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, re
plugin = os.environ["PLUGIN_SRC"]
def read(rel):
    return open(os.path.join(plugin, rel), encoding="utf-8").read()

meta = read("_meta.lua")
ver = meta.split('version = "')[1].split('"')[0]
assert tuple(int(x) for x in ver.split(".")) >= (0, 6, 228), f"版本号低于 0.6.228：{ver}"

more = read("xread/menus/more.lua")
assert 'showMoreListPanel(self, _("更多设置")' in more, "更多面板标题不是“更多设置”"
assert "点击条目进入；点空白处返回。" not in more, "更多面板仍在显示底部提示"
assert "hide_title = true" not in more, "更多面板仍在隐藏标题"
assert "SHARED.services.update.showAboutPanel(self, true)" in more, "更多里的关于本机未要求贴边样式"

panel = read("xread/panels/more_panel.lua")
assert "local edge = opts and opts.edge_panel == true" in panel, "未接入 edge_panel"
assert "local flush = half or edge" in panel, "贴边模式未合并"
assert "bordersize = flush and 0 or 2" in panel, "贴边面板仍有外框"
assert "radius = flush and 0 or 8" in panel, "贴边面板仍有圆角"
assert "card_size.h + pad * 2 + 2" in panel, "贴边面板未按内容收口高度"
m = re.search(r"local row_h = flush and Screen:scaleBySize\((\d+)\)", panel)
assert m and int(m.group(1)) <= 72, "更多设置行高未收紧"


update = read("xread/menus/update.lua") + read("xread/menus/update_about.lua")
bootm = read("xread/menus/boot_manage.lua")
assert "function api.showBootManage(self)" in update, "找不到加载管理入口"
assert "function M.show(self)" in bootm, "找不到加载管理面板"
load = bootm[bootm.find("function M.show(self)"):]
assert 'MB.group_title(_("开机界面"))' in load, "插件管理未使用分组标题"
assert 'title = _("插件管理")' in load, "插件管理面板标题未改名"
assert 'MB.group_title(_("亮度调节"))' in load, "插件管理缺少亮度调节区域"
assert "Frontlight.frontlight_state()" in load and "Toolbar.buildLightControl" in load, "亮度调节未接入能力探测与滑条控件"
assert "MB.card_panel" in load, "加载管理未复用统一面板外壳"
assert "edge = true" in load, "加载管理未使用贴边模式"
assert "PM.row_h" in load, "加载管理行高未走统一 panel_metrics"
pm = read("xread/panels/panel_metrics.lua")
assert "row_h = math.max(Screen:scaleBySize(44)" in pm, "panel_metrics 行高下界被改为非 44"
assert "Screen:scaleBySize(58)" in pm, "panel_metrics 行高上界被改为非 58"

assert "self:showMoreListPanel" not in load, "加载管理仍在走通用大行面板"
assert "function api.showAboutPanel(self, edge_panel)" in update, "关于本机未按入口区分样式"
assert "self._about_panel_edge = edge_panel == true" in update, "关于本机未记录贴边状态"
assert "self._about_panel_edge == true" in update, "关于本机未应用入口样式"
assert "function api._showAboutPanel(self)" in update, "关于本机未改为分组卡片版式"

main = read("main.lua")
assert 'callback = function() SHARED.services.update.showAboutPanel(self) end' in main, "KOReader 主菜单里的关于本机未保持默认居中"

builder = read("xread/panels/menu_builder.lua")
assert "function MenuBuilder.card_panel" in builder, "缺少统一面板外壳"
assert "bordersize = edge and 0 or 2" in builder, "统一面板未按贴边模式去掉外框/圆角"
assert "body_size.h + pad * 2 + 2" in builder, "统一面板未按内容收口高度"

for rel in ("xread/menus/cache.lua", "xread/menus/test.lua"):
    s = read(rel)
    assert "MB.card_panel" in s, f"{rel} 未复用统一面板外壳"
    assert "edge = true" in s, f"{rel} 未使用贴边模式"

print("ui_228_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.6.228 菜单契约未通过"

for f in xread/menus/more.lua xread/menus/cache.lua xread/menus/test.lua xread/menus/update.lua xread/panels/more_panel.lua main.lua; do
    out=$(/opt/koreader/lib/koreader/luajit -e "local fn,e=loadfile([[$PLUGIN_SRC/$f]]); print(fn and 'OK' or e)" 2>&1)
    [ "$out" = "OK" ] || fail "$f: $out"
done

case_finish
