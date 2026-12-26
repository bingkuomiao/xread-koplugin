#!/bin/bash
# TC-320 0.8.90：真机反馈四项（合盖休眠顺序 / 正文设置局部刷新 / 唤醒昼夜反相闪 / 维护按钮按压瞬态）
CASE_ID="320_0890_ui_refresh_feedback"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-320 0.8.90 真机 UI 刷新四项反馈"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, re, subprocess
from pathlib import Path
plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

assert os.environ["XREAD_VERSION_LINE"] in read("_meta"), "版本号与 _meta 不一致"

# 1) 合盖休眠在密码锁屏之前（且二者各自卡片顺序保持）
boot = read("menus/boot_manage")
i_cover, i_pin = boot.find('_("感应休眠")'), boot.find('_("密码锁屏")')
assert i_cover > 0 and i_pin > 0 and i_cover < i_pin, "感应休眠未排在密码锁屏之前"
assert 'MB.card({ cover_row, idle_row })' in boot and 'MB.card({ pin_row, pin_change_row })' in boot, \
    "休眠/锁屏管理卡片结构被破坏"
assert '_("定时休眠")' in boot, "自动休眠未改名为定时休眠"

# 2) 正文设置页所有选项改局部刷新
bsp = read("panels/book_settings_panel")
assert "local function repaintDialog(...)\n            Repaint.setDirty(dialog or \"all\", Repaint.panel_mode(), Repaint.region_of(...))" in bsp, \
    "repaintDialog 未按区域局部刷新"
for token in ("repaintDialog(r)", "repaintDialog(row_widget)",
              "repaintDialog(catalog_swipe_rows[1], catalog_swipe_rows[2])",
              "end, font_face_row)", "end, font_size_row)"):
    assert token in bsp, f"正文设置局部刷新缺少: {token}"
mb = read("panels/menu_builder")
assert "function SegItem:paintTo(bb, x, y) self._screen_rect = Geom:new{" in mb, "分段项未记录屏幕区域"
assert "Repaint.setDirty(target, Repaint.panel_mode(), Repaint.region_of(items[1], items[#items]))" in mb, \
    "分段控件切换仍整面板刷新"

# 3) 解除休眠不再整屏 full 反相闪
pin = read("menus/pinlock")
for token in ("local mode = Repaint.transition_mode()", "UIManager:show(screen, mode)",
              "Repaint.setDirty(runtime.screen, Repaint.panel_mode())",
              'Repaint.setDirty("all", Repaint.panel_mode())',
              "orig_dirty = UIManager.setDirty", 'if mode ~= "full" then return orig_dirty',
              "mode = Repaint.panel_mode()"):
    assert token in pin, f"唤醒刷新契约缺少: {token}"
assert 'Repaint.setDirty("all", "full")' not in pin, "解锁收口仍残留守旧 full 刷新"
assert "UIManager:show(screen, mode, region)" not in pin, "唤醒 PIN 页仍带旧 full/region 调用"

# 4) 维护管理按钮统一 SegButton，按下瞬间黑底白字并局部刷新
sr = read("panels/setting_rows")
for token in ("self._pressed", "local on = self.active or self._pressed",
              "local bg = on and Blitbuffer.COLOR_BLACK", "local fg = on and Blitbuffer.COLOR_WHITE",
              'Timer.after(Timer.key_for(self, "press"), 0.12',
              "function SegButton:free()", "self._screen_rect = Geom:new{",
              "function SegButton:_dirty() if self.on_dirty then self.on_dirty(self) end end"):
    assert token in sr, f"SegButton 按压瞬态契约缺少: {token}"
tst = read("menus/test")
assert "SegButton.on_dirty = function(btn) paint(Repaint.region_of(btn)) end" in tst, \
    "维护管理未接按钮局部刷新"
assert tst.count("SegButton:new") >= 8 and not re.search(r"(?<!Seg)Button:new", tst), "维护管理按钮未统一为 SegButton"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("panels/book_settings_panel", "panels/menu_builder", "panels/setting_rows",
            "menus/test", "menus/pinlock", "menus/boot_manage"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0890_ui_refresh_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.90 UI 刷新四项静态契约未通过"

/opt/koreader/lib/koreader/luajit "$TESTS_DIR/lib/segbutton_unit_test.lua" "$PLUGIN_SRC" \
    || fail "SegButton 按压瞬态单测未通过"
/opt/koreader/lib/koreader/luajit "$TESTS_DIR/lib/pinlock_unit_test.lua" "$PLUGIN_SRC" \
    || fail "PIN 锁屏单测未通过"

case_finish