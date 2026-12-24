#!/bin/bash
# TC-219 0.7.82：插件管理新增「书架布局」4x4 / 3x3 选项
# ① 插件管理页包含书架布局分组、4x4布局、3x3布局、shelf_layout 持久化。
# ② miui_shelf 按模式产出 4x4（16 本/页）/ 3x3（9 本/页），书架、封面队列与视图同源。
# ③ 模拟器实跑：3x3 下 20 本→3 页、每页 9；4x4 下 20 本→2 页、每页 16。
# ④ 版本号推进到 0.7.88。
CASE_ID="219_0782_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-219 0.7.82 书架布局 4x4/3x3 回归"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta.lua")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta.lua 不一致"

settings = read("xread/core/settings_log.lua")
assert "function api.shelfLayoutMode(self)" in settings, "缺少 shelfLayoutMode 设置读取入口"
assert 'api.getSetting(self, "shelf_layout", "4x4")' in settings, "默认书架布局不是 4x4"
assert 'v == "3x3"' in settings, "未识别 3x3 布局"

upd = read("xread/menus/update.lua") + "\n" + read("xread/menus/boot_manage.lua")
assert 'MB.group_title(_("书架布局"))' in upd, "插件管理缺少「书架布局」区域"
assert '_("4x4布局")' in upd and '_("3x3布局")' in upd, "缺少 4x4布局 / 3x3布局 选项"
assert '_("每页 4 行 4 列")' in upd and '_("每页 3 行 3 列")' in upd, "缺少行列说明"
assert 'SHARED.services.settings_log.saveSetting(self, "shelf_layout", key)' in upd, "选择书架布局未持久化"

lay = read("xread/uikit/layout.lua")
assert "function M.shelf_grid(mode)" in lay, "缺少书架网格模式归一函数"
assert '["3x3"] = 3' in lay, "缺少 3x3 网格尺寸"
assert "function M.miui_shelf(num_books, mode)" in lay, "miui_shelf 未接收布局模式"
assert "local columns, rows = M.shelf_grid(mode)" in lay, "miui_shelf 未按模式同步行列"

fsv = read("xread/uikit/full_shelf_view.lua")
assert "Layout.miui_shelf(#(self.opts.books or {}), self.opts.layout_mode)" in fsv, \
    "书架视图未使用 layout_mode"
assert "self.perpage = columns * rows" in fsv, "每页张数未按行列计算"

bsv = read("xread/book/bookshelf_view.lua")
assert "Layout.miui_shelf(#books, SHARED.services.settings_log.shelfLayoutMode(self))" in bsv, "书架分页未跟随布局设置"

sui = read("xread/host/shelf_ui.lua")
assert "layout_mode = shelf_mode" in sui, "书架视图未传入 layout_mode"
assert sui.count("Layout.miui_shelf(#books, shelf_mode)") >= 2, "书架封面队列未跟随布局模式"

cp = read("xread/cache/cover_pipeline.lua")
assert "Layout.miui_shelf(#books, SHARED.services.settings_log.shelfLayoutMode(self))" in cp, "后台补封面未跟随布局设置"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/core/settings_log.lua", "xread/menus/update.lua", "xread/uikit/layout.lua",
            "xread/uikit/full_shelf_view.lua", "xread/book/bookshelf_view.lua",
            "xread/host/shelf_ui.lua", "xread/cache/cover_pipeline.lua",
            "dev/autotest_home_flow.lua", "_meta.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0782_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.82 契约未通过"

export XREAD_SHOT_PATH="$EMU_LOG_DIR/219_layout.png"
emu_start "home" "shelf_layout_switch"
emu_wait_mark "flow=shelf_layout_switch done" 180
assert_no_fatal
emu_stop

grep -q 'shelf_layout_unit 4x4 rows=4 cols=4 page_size=16' "$EMU_LOG" || fail "4x4 布局几何不是 4行4列/16本"
grep -q 'shelf_layout_unit 3x3 rows=3 cols=3 page_size=9' "$EMU_LOG" || fail "3x3 布局几何不是 3行3列/9本"
grep -q 'shelf_layout_view mode=3x3 got=3x3 perpage=9 pages=3' "$EMU_LOG" || fail "3x3 视图每页/页数不对"
grep -q 'shelf_layout_view mode=4x4 got=4x4 perpage=16 pages=2' "$EMU_LOG" || fail "4x4 视图每页/页数不对"
grep -q 'flow=shelf_layout_switch done .*verdict=PASS' "$EMU_LOG" || fail "书架布局切换运行时未通过"
grep -E 'shelf_layout_(unit|view)|flow=shelf_layout_switch done' "$EMU_LOG" | tail -12 | while read -r l; do log "  $l"; done

# 插件管理页面实开截图：确认新增区域可构建、绘制、无致命错误。
SHOT="$EMU_LOG_DIR/219_boot_manage.png"
EMU_LOG="$EMU_LOG_DIR/219_boot_manage.emu.log"
emu_start "home" "boot_manage"
if emu_wait_mark "flow=boot_manage done" 180; then
    emu_settle 3
    emu_shot
    assert_shot 20000 || fail "插件管理面板截图无效"
    assert_no_fatal || fail "插件管理页出现致命错误"
    grep -q 'boot_manage_open current=.* shelf_layout=4x4' "$EMU_LOG" || fail "插件管理未读到默认 4x4 书架布局"
fi
emu_stop

case_finish