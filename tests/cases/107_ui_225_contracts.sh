#!/bin/bash
# TC-107 0.6.225 界面整改契约
# 钉住本轮用户明确要求：
#   1) 首页向左第一下直接进完整书架，不再先翻首页自己的 8 本/页；
#   2) 「更多」贴屏幕边缘、无标题文字；
#   3) 「加载管理 / 缓存管理 / 测试管理」都走贴边上半屏；「关于本机」保持原样；
#      用户明确要求「插件管理」保持原有系统菜单形态。
CASE_ID="107_ui_225_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-107 0.6.225 界面契约"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, sys
plugin = os.environ["PLUGIN_SRC"]
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

meta = read("_meta.lua")
ver = meta.split('version = "')[1].split('"')[0]
assert tuple(int(x) for x in ver.split(".")) >= (0, 6, 225), f"版本号低于 0.6.225：{ver}"

home = read("xread/home/home_screen.lua")
assert ('to_shelf first' in home or 'to_shelf direct' in home), "首页第一下滑未改为直进完整书架"
assert "to_home page=" not in home, "首页仍在先翻自己的分页"

panel = read("xread/panels/more_panel.lua")
assert "hide_title" in panel, "更多面板未支持标题开关"
assert "local edge_margin = flush and 0" in panel, "贴边面板仍有外边距"
assert "local W = flush and sw" in panel, "贴边面板未贴左右边"
assert "edge_panel" in panel, "更多面板未支持 edge_panel 贴边模式"

more = read("xread/menus/more.lua")
assert "_(\"更多设置\")" in more, "「更多」标题未改为“更多设置”"
assert "hide_title = true" not in more, "「更多」仍在隐藏标题"
assert "half_screen = true" in more, "「更多」未走半屏"
assert 'label = _("系统管理")' in more and "SHARED.services.home.openReaderMenuFromHome(self)" in more, "「系统管理」入口未指向原系统菜单"
assert 'label = _("插件管理")' in more and "SHARED.services.boot.showBootManage(self)" in more, "「插件管理」入口未指向开机/亮度管理页"

# 0.6.227 起「加载管理 / 缓存管理 / 测试管理 / 更多」统一走 menu_builder 的 card_panel，
# 贴边几何在 menu_builder 收成一处：edge=true → 无边框 / 无外边距 / 顶部对齐。
mb = read("xread/panels/menu_builder.lua")
assert "local edge = opts.edge == true" in mb, "card_panel 未集中处理 edge 贴边"
assert "bordersize = edge and 0 or 2" in mb, "edge 面板仍有外框"
assert 'align = edge and "top" or nil' in mb, "edge 面板未顶部对齐"
assert "margin = edge and 0 or Screen:scaleBySize(12)" in mb, "edge 面板仍有外边距"

update = read("xread/menus/update.lua")
about_src = read("xread/menus/update_about.lua")
bootm = read("xread/menus/boot_manage.lua")
assert "function api.showBootManage(self)" in update, "找不到插件管理入口"
assert "function M.show(self)" in bootm, "找不到插件管理面板"
boot = bootm[bootm.find("function M.show(self)"):]
assert "MB.card_panel{" in boot and "edge = true" in boot, "插件管理未走贴边 card_panel"
assert '优先请求后端版本校验；后端不可访问或不存在更新时，加载插件目录本地安装包（zip 为测试版本，tar.gz 为正式发布版本），校验确认后自动安装并重启。' in about_src, "关于本机提示文案未按最新要求更新"

for rel in ("xread/menus/cache.lua", "xread/menus/test.lua"):
    s = read(rel)
    assert "MB.card_panel{" in s and "edge = true" in s, f"{rel} 未走贴边 card_panel"

about = about_src
assert "self._about_panel_edge = edge_panel == true" in about, "关于本机未按入口区分贴边/居中"
assert "local edge = self._about_panel_edge == true" in about, "关于本机未把入口标记接到 edge"
print("ui_225_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.6.225 界面契约未通过"

case_finish
