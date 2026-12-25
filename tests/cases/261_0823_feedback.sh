#!/bin/bash
# TC-261 0.8.24：正文设置目录管理样式 / 插件管理标题改名 / 整屏面板无滚动条与空白关闭
CASE_ID="261_0823_feedback"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-261 0.8.24 真机反馈三项"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

assert __import__("os").environ["XREAD_VERSION_LINE"] in read("_meta"), "版本号与 _meta 不一致"

bsp = read("panels/book_settings_panel")
assert 'groupTitle(_("目录管理"))' in bsp, "设置页目录分组未改名目录管理"
assert 'groupTitle(_("目录翻页"))' not in bsp, "设置页仍保留旧目录翻页分组名"
assert 'face_desc = Font:getFace("cfont", 15)' in bsp, "目录管理右侧描述字号缺失"
for txt in ('_("上滑翻页")', '_("下滑翻页")'):
    assert txt in bsp, f"目录管理缺选项文案：{txt}"
assert 'setLabel((up and "● " or "○ ") .. _("上滑翻页"))' in bsp, "目录管理首行未用 radio 样式"
assert 'setLabel((not up and "● " or "○ ") .. _("下滑翻页"))' in bsp, "目录管理次行未用 radio 样式"
assert "setSelected(up)" in bsp and "setSelected(not up)" in bsp, "目录管理选中行未同步"
assert "selected = catalog_swipe_up" in bsp and "selected = not catalog_swipe_up" in bsp, "目录管理初始选中底色缺失"
assert 'saveSetting(self, "catalog_swipe", mode)' in bsp, "目录管理未持久化"
assert 'MenuBuilder.layout{ edge = true }' in bsp and 'MB.card_panel{' in bsp and 'edge = true' in bsp, "正文设置页未改为缓存管理同款贴顶卡片"
assert "fullscreen = true" not in bsp, "正文设置页仍使用全屏页"
assert "点右上角 ✕ 或弹窗外区域关闭。" not in bsp, "正文设置页应去掉最后一行关闭提示"

upd = read("menus/update") + "\n" + read("menus/boot_manage")
maint = read("menus/test")
assert '屏保管理' not in read("menus/boot_manage"), "插件管理仍残留屏保管理区域"
assert '_("后端壁纸文件")' in maint, "维护管理缺少后端壁纸文件标签"
assert '_("后端壁纸")' not in maint, "维护管理壁纸标签不应改名"
assert "fullscreen = true" in upd, "插件管理未传 fullscreen"

mb = read("panels/menu_builder")
assert "local function no_bar_scroll" in mb, "缺少无滚动条容器"
assert "function MenuBuilder.layout(opts)" in mb and "opts.edge == true" in mb and "fullscreen or" in mb, "layout 未支持 fullscreen/edge"
assert "local fullscreen = opts.fullscreen == true" in mb and mb.count("no_bar_scroll(") >= 3, "超屏时未切无滚动条容器"
assert "close_w - pad - (opts.title_extra or 0)" in mb, "标题行关闭按钮宽度未扣全，仍会横向溢出"
assert "fullscreen_blank_close = fullscreen" in mb and "dim_backdrop = not fullscreen" in mb, "整屏面板未启用空白关闭且关闭背景暗化"
assert "frame.width, frame.height = sw, sh" in mb, "整屏面板未铺满屏幕"

modal = read("uikit/modal")
assert "opts.fullscreen_blank_close == true" in modal, "Modal 未识别整屏空白关闭"
assert "function M.current()" in modal, "Modal 缺少当前实例读取口"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("panels/menu_builder", "panels/book_settings_panel",
            "menus/update", "menus/settings", "uikit/modal",
            "_meta"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("feedback_0823_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.24 三项 UI 反馈静态契约未通过"

emu_start "open" "fullscreen_panels_unit"
emu_wait_mark "flow=fullscreen_panels_unit done" 150
assert_no_fatal
emu_stop

grep -qE "fs_book_geom w=1072 h=[0-9]+ full=false" "$EMU_LOG" || fail "正文设置页未改为全宽贴顶卡片"
grep -qF "fs_book_blank_closed=true" "$EMU_LOG" || fail "正文设置页点弹窗外未关闭"
grep -qF "fs_boot_geom w=1072 h=1448 full=true" "$EMU_LOG" || fail "插件管理页未整屏铺满"
grep -qF "fs_boot_blank_closed=true" "$EMU_LOG" || fail "插件管理页点空白未关闭"

case_finish