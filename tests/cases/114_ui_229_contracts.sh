#!/bin/bash
# TC-114 0.6.229 首页农历日期、WiFi 图标与统一面板契约
# 1) 首页日期行为「MM月DD日周X·干支年X月X日」；
# 2) 点 WiFi 图标不跳书架；
# 3) 加载/缓存/测试/关于本机复用统一标题分割线。
CASE_ID="114_ui_229_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-114 0.6.229 首页日期/WiFi/面板契约"

python3 - "$PLUGIN_SRC" <<'PY'
import os, sys
plugin = sys.argv[1]
def read(rel):
    return open(os.path.join(plugin, rel), encoding="utf-8").read()

for rel in ("xread/home/home_date.lua", "xread/home/home_screen.lua", "xread/home/home_ticker.lua"):
    assert os.path.exists(os.path.join(plugin, rel)), f"缺少 {rel}"

home = read("xread/home/home_screen.lua")
assert 'date_text = HomeDate.format()' in home, "首页未使用统一农历日期"
assert 'on_quick_panel = function() SHARED.services.shelf.openShelf(self) end' in home, "首页快捷面板入口被误删"

ticker = read("xread/home/home_ticker.lua")
assert 'HomeDate.format()' in ticker, "分钟心跳未同步农历日期"

# 0.6.282：首页布局拆到 xread/home/layout.lua，WiFi 图标绑定随之搬家
view = read("xread/home/home_view.lua") + "".join(
    read("xread/home/" + f) for f in sorted(os.listdir(os.path.join(plugin, "xread/home"))) if f.endswith(".lua"))
assert 'end,self.opts.on_wifi,0)' in view, "WiFi 仍回退到书架快捷入口"
assert 'self.opts.on_wifi or self.opts.on_quick_panel' not in view, "WiFi 仍有快捷入口回退"

builder = read("xread/panels/menu_builder.lua")
assert "function MenuBuilder.panel_header" in builder, "缺少统一标题分割线组件"
assert "function MenuBuilder.card_panel" in builder, "缺少统一面板外壳"
update = read("xread/menus/update.lua") + read("xread/menus/update_about.lua")
assert 'require("xread.panels.info_panel")' in update, "关于面板未接统一只读信息卡组件"
assert 'title = _("版本更新")' in update, "关于本机标题未改为版本更新"
assert "zip 为测试版本" in update and "tar.gz 为正式发布版本" in update, "更新包说明缺失"
assert "不支持 tgz" not in update, "更新包说明仍残留“不支持 tgz”"
assert "beta 测试包" not in update and "优先请求后端版本校验" in update, "更新包说明仍是旧文案"
cache = read("xread/menus/cache.lua")
assert "首屏预缓存最长时间" in cache and "首屏预缓存最大页数" in cache, "缓存文案未改为首屏预缓存"
assert "首话缓存最长时间" not in cache and "首话缓存最大页数" not in cache, "缓存旧文案仍残留"
assert 'groupTitle(_("额度"))' not in cache, "缓存管理仍保留独立额度区"
assert "card({ stepper_row, quota_row, novel_usage })" in cache, "章节额度/小说占用未并入小说区"
assert "card({ pref_row, budget_row, pages_row, comic_row, comic_usage })" in cache, "漫画额度/漫画占用未并入漫画区"
assert 'text = _("实际总占用")' not in cache, "缓存管理仍有旧的总额占用块"
assert '清理封面/目录' not in cache and '清封面' not in cache and '清目录' not in cache, "缓存管理仍残留清理封面/目录入口行"
assert 'bookTypeMaps' in cache and '章节 %1 · 封面 %2 · 目录 %3' in cache and '漫画 %1 · 封面 %2 · 目录 %3' in cache, "封面/目录占用未按小说漫画拆分统计"
stats = read("xread/book/reading_stats.lua")
assert 'T(_("笔记 %1 条")' not in stats, "阅读记录仍统计笔记条数"
assert "width = w, height = h" in stats and "width = w - scaled(6)" not in stats, "阅读记录页签未铺满内容卡宽度"
# 0.6.232 布局统一到 xread/uikit/layout.lua 的 M.stats(top_count)，断言随迁移改指向
layout = read("xread/uikit/layout.lua")
assert "scaled(150)" in layout and "scaled(148)" in layout, "阅读记录概览/趋势高度未同步紧凑化"
assert "math.min(top_count or 0, 5)" in layout, "阅读记录排行上限不是 5 本（0.6.291 由 4 扩到 5）"
assert "max_list_h = max_list_h" in layout, "阅读记录排行可用高度没回传给渲染侧（0.6.291）"
assert "row_gap = scaled(14)" in layout, "阅读记录排行行距没放宽到 14dp（0.6.291）"
# 0.6.286：书架页的退回首页回调随 showMiuiShelfGrid 搬进 xread/host/shelf_ui.lua
shelf_ui = read("xread/host/shelf_ui.lua")
assert "on_swipe_back = returnToHome" in shelf_ui, "书架退回首页回调未接"
home = read("xread/home/home_screen.lua")
# 0.6.276：首页是书架第 0 页，左箭头没有上一页，不再跳「书架末页」
assert 'self:showBookshelf("last"' not in home, "首页左箭头仍在跳书架末页"
assert 'Plog.dlog("home_shelf_page", "to_shelf first")' in home, "首页右箭头未接书架第 1 页"
view = read("xread/home/home_view.lua") + "".join(
    read("xread/home/" + f) for f in sorted(os.listdir(os.path.join(plugin, "xread/home"))) if f.endswith(".lua"))
# 0.6.276：首页页脚左灰右亮（第 0 页），不再 wrap 全亮
assert "can_prev = false, can_next = true" in view, "首页翻页箭头未按第 0 页配置"
assert "wrap = true" not in view, "首页翻页箭头仍是环形全亮"
shelf = read("xread/uikit/full_shelf_view.lua")
assert "function GridShelfWidget:_prev()" in shelf and "function GridShelfWidget:_next()" in shelf, "书架首末页未接入首页"
assert "self:_next()" in shelf and "self:_prev()" in shelf, "书架滑动未复用箭头翻页逻辑"
# 0.6.276：末页右键不环回首页
assert "已经是末页，右键/向左滑都没有下一页" in shelf, "末页右键仍在环回首页"
for rel in ("xread/menus/cache.lua", "xread/menus/test.lua"):
    assert "MB.card_panel" in read(rel), f"{rel} 未复用统一面板外壳"

print("ui_229_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.6.229 静态契约未通过"

date_out=$(/opt/koreader/lib/koreader/luajit -e "package.path='$PLUGIN_SRC/?.lua;'..package.path; local D=require('xread.home.home_date'); print(D.format({year=2026,month=12,day=8,wday=3}))" 2>&1)
[ "$date_out" = "12月8日周二·丙午年十月三十" ] || fail "农历日期格式错误：$date_out"

# Wi-Fi 图标点击不应切到书架：点击前后画面应基本一致。
emu_start "home"
emu_wait_mark "mode=home done" 180
emu_settle 10
wid=$(xdotool search --name KOReader 2>/dev/null | head -1)
[ -n "$wid" ] && xdotool windowmove "$wid" 0 0 && sleep 2
import -window root "$RUN_DIR/114_before_wifi.png"
# 0.7.58：顶栏账号格宽度变化后，WiFi 图标中心约在 (465,55)；旧坐标 375 会点中账号名。
xdotool mousemove 465 55 click 1
sleep 2
emu_settle 4
import -window root "$RUN_DIR/114_after_wifi.png"
assert_no_fatal

python3 - "$RUN_DIR/114_before_wifi.png" "$RUN_DIR/114_after_wifi.png" <<'PY'
import sys
from PIL import Image, ImageChops
a = Image.open(sys.argv[1]).convert("L")
b = Image.open(sys.argv[2]).convert("L")
if a.size != b.size:
    print("verdict=FAIL size"); sys.exit(1)
diff = ImageChops.difference(a, b)
changed = sum(1 for v in diff.getdata() if v > 24)
ratio = changed / (a.size[0] * a.size[1])
print("changed=%d ratio=%.4f" % (changed, ratio))
print("verdict=%s" % ("PASS" if ratio < 0.03 else "FAIL"))
PY
[ "$?" -eq 0 ] || fail "Wi-Fi 点击后画面变化异常，可能仍跳转书架"

case_finish
emu_stop
