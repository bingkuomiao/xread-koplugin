#!/bin/bash
# TC-152 0.6.282 结构契约（日志门面 + home_view 拆分第一批）
# 钉住：
#   1) 日志唯一入口 plog.lua 有级别闸/重定向钩子，五个旧包装都经 emit/trace 统一出口；
#   2) 首页三层已拆开：home/cards.lua（卡片）、home/layout.lua（布局）、home/events.lua（事件），
#      home_view 只留装配与更新；
#   3) home_view 行数守住 ≤1000（0.6.282 实测 907，拆分收益不许回吐）。
CASE_ID="152_282_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-152 0.6.282 日志门面与首页拆分"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, re
from pathlib import Path
root = Path(os.environ["PLUGIN_SRC"])

def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta.lua")
ver = re.search(r'version\s*=\s*"([0-9.]+)"', meta).group(1)
assert tuple(int(x) for x in ver.split(".")) >= (0, 6, 282), f"版本早于 0.6.282：{ver}"

plog = read("xread/core/plog.lua")
assert "function M.setLevel(" in plog, "缺少日志级别闸"
assert "function M.setSink(" in plog, "缺少日志重定向钩子"
assert "local function allowed(" in plog, "缺少级别判定"
assert "local function emit(" in plog, "缺少统一出口 emit"
for name in ("dlog", "dlogw", "dlogd", "tlog", "tlogd"):
    assert re.search(r'function M\.%s\(' % name, plog), f"日志包装 {name} 丢失"
    seg = plog[plog.find("function M.%s(" % name):]
    seg = seg[:seg.find("end")]
    assert ("emit(" in seg) or ("trace(" in seg), f"{name} 没走统一出口"

hv = read("xread/home/home_view.lua")
assert 'require("xread.home.cards")' in hv, "home_view 未接入 cards 模块"
assert "local Cards = require" in hv, "cards 未做本地别名"
assert "Cards.hero_card(" in (hv + read("xread/home/layout.lua")), "卡片调用未改走 Cards"
assert "local function hero_card(" not in hv, "hero_card 定义仍留在 home_view"
lines = hv.count("\n") + 1
assert lines <= 1000, f"home_view 行数 {lines} 超过 1000（拆分收益回吐）"

layout = read("xread/home/layout.lua")
events = read("xread/home/events.lua")
assert 'require("xread.home.layout")' in hv, "home_view 未接入 layout 模块"
assert 'require("xread.home.events")' in hv, "home_view 未接入 events 模块"
for fn in ("function M._build_sections(", "function M._build_header(", "function M._metrics("):
    assert fn in layout, f"layout 缺少 {fn}"
for fn in ("function M.handleEvent(", "function M.onHomeShelfSwipe("):
    assert fn in events, f"events 缺少 {fn}"
assert "HomeWidget.handleEvent = Events.handleEvent" in hv, "事件层未挂回 HomeWidget"
assert "HomeWidget._build_header = Layout._build_header" in hv, "布局层未挂回 HomeWidget"

cards = read("xread/home/cards.lua")
hero_cards = read("xread/home/cards_hero.lua")
for fn in ("local function shelf_book_card(", "local function action_bar("):
    assert fn in cards, f"cards 缺少 {fn}"
assert "local function hero_card(" in hero_cards and "local function hero_card_classic(" in hero_cards, "cards_hero 缺少 Hero 构建器"
assert "return {" in cards and "hero_card = CardsHero.hero_card" in cards, "cards 没有导出构建器"
print("p_282_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.6.282 结构契约未通过"

for f in xread/core/plog.lua xread/home/cards.lua xread/home/cards_hero.lua xread/home/layout.lua xread/home/events.lua xread/home/home_view.lua; do
    out=$(/opt/koreader/lib/koreader/luajit -e "local fn,e=loadfile([[$PLUGIN_SRC/$f]]); print(fn and 'OK' or e)" 2>&1)
    [ "$out" = "OK" ] || fail "$f: $out"
done

case_finish
