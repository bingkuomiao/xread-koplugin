#!/bin/bash
# TC-212 0.7.73 真机反馈契约
# ① Card 局部刷新区域必须按真实落点（无失效 top_ratio 偏移）计算，避免底部旧按钮残影；
# ② setText 高度变化时用 panel_mode 清底，高频同高刷新仍走 ui；
# ③ 面板原地改字统一 panel_mode，避免其他弹窗/设置页的同类残影；
# ④ 完全回退 Kindle 锁屏/霍尔传感器代码（0.7.70 默认开启 + 0.7.72 补救补丁）。
CASE_ID="212_0773_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-212 0.7.73 升级弹窗残影根因与 Kindle 锁屏回退契约"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

card = read("xread/uikit/dialog_card.lua")
# 根因：CenterContainer 不消费 dimen.x/y，_card_rect 若带 -top_ratio*sh 会整体上移 58px，
# 导致旧/新矩形并集漏掉卡片底部，旧「取消」按钮留在屏上。
build = card[card.index("function Card:_build"):card.index("function Card:_redrawAfterRebuild")]
assert "x = 0, y = 0, w = sw, h = sh" in build, "Card CenterContainer 仍带偏移 dimen"
assert "cc_y" not in build and "top_ratio * sh" not in build, "Card _build 仍使用失效的 top_ratio 偏移"
assert "local ry = math.floor((sh - rh) / 2)" in build, "_card_rect 未按真实居中落点计算"

rebuild = card[card.index("function Card:_redrawAfterRebuild"):card.index("function Card:setContent")]
assert 'Repaint.setDirty("all", mode or "ui", rect)' in rebuild, "重建刷新未按区域清底"
assert "math.min(sw" in rebuild and "math.min(sh" in rebuild, "刷新区域未裁剪到屏幕范围"

set_text = card[card.index("function Card:setText"):card.index("function Card:buttonCenter")]
assert 'local mode = (self._card_h ~= old_h) and Repaint.panel_mode() or "ui"' in set_text, \
    "setText 未按高度变化切 panel_mode"

at = read("xread/uikit/card_autotest.lua")
assert "-m.top_ratio * sh" not in at and "-m.top_ratio * Screen:getHeight()" not in at, \
    "card_autotest 仍使用失效 top_ratio 偏移"
assert "math.floor((sh - card._card_h) / 2)" in at, "card_autotest 未按真实居中落点计算"

info = read("xread/panels/info_panel.lua")
assert 'Repaint.setDirty(d, "ui")' not in info and \
    ("Repaint.setDirty(d, Repaint.panel_mode())" in info or \
     "Repaint.setDirty(d, Repaint.panel_mode(), rect)" in info), \
    "InfoPanel 原地改字未使用 panel_mode"

mbld = read("xread/panels/menu_builder.lua")
seg = mbld[mbld.index("function MenuBuilder.segmented"):]
assert 'Repaint.setDirty(target, "ui")' not in seg and \
    "Repaint.setDirty(target, Repaint.panel_mode())" in seg, "分段按钮刷新未使用 panel_mode"

cache = read("xread/menus/cache.lua")
assert 'UIManager:setDirty(dialog or "all", "ui")' not in cache, "缓存管理原地改字仍用 ui"
assert cache.count("Repaint.setDirty(dialog or \"all\", Repaint.panel_mode())") == 2, \
    "缓存管理原地改字未全部切 panel_mode"

test_menu = read("xread/menus/test.lua")
assert 'UIManager:setDirty(dialog, "ui")' not in test_menu and \
    "Repaint.setDirty(dialog, Repaint.panel_mode())" in test_menu, "测试管理面板改高后未使用 panel_mode"

main = read("main.lua")
for token in ("ensureKindleCoverEvents", "kindle_cover", "kindle_hall_effect_sensor_enabled",
              "onToggleHallSensor", "hasHallSensor", "feature_kindle_cover"):
    assert token not in main, "main.lua 仍残留 Kindle 锁屏/霍尔代码: %s" % token
assert 'local Device       = require("device")' not in main, "main.lua 残留仅霍尔使用的 Device 依赖"
assert 'local Screen       = Device.screen' not in main, "main.lua 残留仅霍尔使用的 Screen 依赖"

for rel in ("xread/uikit/dialog_card.lua", "xread/uikit/card_autotest.lua", "xread/panels/info_panel.lua",
            "xread/panels/menu_builder.lua", "xread/menus/cache.lua", "xread/menus/test.lua", "main.lua"):
    txt = read(rel)
    for token in ("kindle_cover", "kindle_hall_effect_sensor_enabled", "onToggleHallSensor", "hasHallSensor"):
        assert token not in txt, "%s 残留 Kindle 锁屏/霍尔标识: %s" % (rel, token)

meta = read("_meta.lua")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta.lua 不一致"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/uikit/dialog_card.lua", "xread/uikit/card_autotest.lua",
            "xread/panels/info_panel.lua", "xread/panels/menu_builder.lua",
            "xread/menus/cache.lua", "xread/menus/test.lua", "main.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)

print("0773_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.73 契约未通过"

case_finish