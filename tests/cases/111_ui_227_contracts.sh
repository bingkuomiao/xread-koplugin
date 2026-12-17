#!/bin/bash
# TC-111 0.6.227 书架首屏去重与计时契约
# 钉住本轮性能修复：
#   1) 书架 _build 拆出 header/cards/footer 三段，并使用聚合计时；
#   2) 首屏 on_page_changed 页码未变时不得再次 updateItems 重建；
#   3) 冷启动无缓存路径有 boot_net 起止标记。
CASE_ID="111_ui_227_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-111 0.6.227 书架首屏去重与计时"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os
plugin = os.environ["PLUGIN_SRC"]
def read(rel):
    return open(os.path.join(plugin, rel), encoding="utf-8").read()

meta = read("_meta.lua")
ver = meta.split('version = "')[1].split('"')[0]
assert tuple(int(x) for x in ver.split(".")) >= (0, 6, 227), f"版本号低于 0.6.227：{ver}"

perf = read("xread/core/perf.lua")
for fn in ("function M.now_ms()", "function M.add(key, ms, note)", "function M.flush(key, note)"):
    assert fn in perf, f"Perf 缺少聚合接口：{fn}"

shelf = read("xread/xreadui/full_shelf_view.lua")
for key in ("shelf_build_header", "shelf_build_cards", "shelf_build_footer", "shelf_card", "shelf_card_image"):
    assert key in shelf, f"书架缺少分段计时 {key}"
assert 'perf = "shelf_card_image"' in shelf, "封面造图未指定 shelf_card_image 计时标签"
assert 'Perf.flush("shelf_card_image")' in shelf, "封面解码聚合未输出"
prims = read("xread/xreadui/ui_primitives.lua")
assert 'if opts.perf then' in prims and 'Perf.add(opts.perf' in prims, "ui_primitives.cover 未按 opts.perf 记造图耗时"

# 0.6.286：书架九宫格已搬进 xread/host/shelf_ui.lua
shelf_ui = read("xread/host/shelf_ui.lua")
assert "local last_page = tonumber(page) or 1" in shelf_ui, "首屏页码基线缺失"
assert "local changed = page_no ~= last_page" in shelf_ui, "首屏未判断页码是否变化"
assert "if not changed then return end" in shelf_ui, "页码未变时仍会 updateItems 重建"
assert "shelf_view:updateItem(i, mb)" in shelf_ui, "翻页封面补刷应逐格更新"
assert "shelf_view:updateItems()" not in shelf_ui, "翻页走整页重建会清掉页缓存"
assert "_page_cache" in shelf and "shelf_page_flip" in shelf, "书架缺少翻页页缓存/计时"

home = read("xread/home/home_screen.lua")
assert 'Perf.mark("boot_net", "cold=1")' in home, "冷启动网络阶段缺少 boot_net 起点"
assert 'Perf.mark("boot_net_done"' in home, "冷启动网络阶段缺少 boot_net 终点"
print("ui_227_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.6.227 契约未通过"

for f in xread/core/perf.lua xread/xreadui/full_shelf_view.lua xread/home/home_screen.lua main.lua; do
    out=$(/opt/koreader/lib/koreader/luajit -e "local fn,e=loadfile([[$PLUGIN_SRC/$f]]); print(fn and 'OK' or e)" 2>&1)
    [ "$out" = "OK" ] || fail "$f: $out"
done

case_finish
