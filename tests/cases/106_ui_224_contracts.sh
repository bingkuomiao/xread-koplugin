#!/bin/bash
# TC-106 0.6.224 界面与交互整改契约
# 覆盖：更多半屏/菜单迁移、日志导出后端路径、前端日志文案、
#      切章/切源/更新进度卡 ack、首页翻书架手势区、页脚紧凑高度。
CASE_ID="106_ui_224_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-106 0.6.224 界面与交互契约"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel):
    if rel.endswith("home/home_view.lua"):
        hdir = __import__("xread_contract").resolve_path("xread/home", root)
        return (__import__("xread_contract").read_text(rel, root) + "\n"
                + "\n".join(p.read_text(encoding="utf-8") for p in sorted(hdir.glob("*.lua"))))
    if rel.endswith("feature_quick_actions.lua"):
        qdir = __import__("xread_contract").resolve_path("xread/quick", root)
        return (__import__("xread_contract").read_text(rel, root) + "\n"
                + "\n".join(p.read_text(encoding="utf-8") for p in sorted(qdir.glob("*.lua"))))
    return __import__("xread_contract").read_text(rel, root)

more = read("xread/menus/more.lua")
panel = read("xread/panels/more_panel.lua")
modal = read("xread/uikit/modal.lua")
main = read("main.lua")
test = read("xread/menus/test.lua")
diag = read("xread/core/diag.lua")
update = read("xread/menus/update.lua")
quick = read("xread/feature/feature_quick_actions.lua")
home = read("xread/home/home_screen.lua")
home_view = read("xread/home/home_view.lua")
meta = read("_meta.lua")
ver = meta.split('version = "')[1].split('"')[0]
assert tuple(int(x) for x in ver.split(".")) >= (0, 6, 225), f"版本号低于 0.6.225：{ver}"

# 1) 更多：半屏；移除我的书架/本地书架；本地书架迁到主菜单我的书架下方
assert "half_screen = true" in more, "更多面板未传 half_screen"
assert 'label = _("我的书架")' not in more, "更多面板仍保留我的书架"
assert 'label = _("本地书架")' not in more, "更多面板仍保留本地书架"
assert "half_screen == true" in panel, "showMoreListPanel 未支持 half_screen"
assert 'align = "top"' in panel or 'flush and "top"' in panel, "半屏顶部对齐未接入"
assert 'align == "top"' in modal, "Modal 未支持顶部对齐"
assert 'text = _("我的书架")' in main, "主菜单缺少我的书架"
assert 'text = _("本地书架")' in main, "主菜单缺少本地书架"
my = main.find('text = _("我的书架")')
local_shelf = main.find('text = _("本地书架")')
assert my > 0 and local_shelf > my, "本地书架不在我的书架下面"

# 2) 日志导出：后端路径 + 前端日志文件
# 0.6.270（#1）：后端路径不再拼进状态行，改为独立「后端日志文件」块，固定两行高
assert "后端路径" not in test, "状态行仍拼后端路径（0.6.270 起改为独立块）"
# 0.6.271（#1）：「前端日志文件：路径」「后端日志文件：路径」，未导出时后端整块不出现
assert '_("后端日志文件：")' in test, "缺少「后端日志文件：」行"
assert '_("前端日志文件：")' in test, "缺少「前端日志文件：」行"
assert "self._test_backend_url" in test, "后端日志行未按导出状态显隐"
assert "_test_status" in test, "重开面板未恢复上次结论"
assert "up_target" in test, "导出提示未使用上传返回的后端目标"
assert "hint_line_h * 2" in test, "后端日志块未固定两行高度"
assert "诊断日志文件：" not in test, "灰色提示仍写诊断日志文件"
assert 'ctlRow(_("前端日志文件")' in test, "缺少前端日志文件控制行"
assert "local function fail(msg) return false, msg, target end" in diag, "上传失败未回传后端目标路径"
assert ("Paths.debugLogPath()" in test or "self:debugLogPath()" in test), \
    "前端日志路径未取 debugLogPath（0.6.251 起走 core/paths 单例）"

# 3) 进度卡三段式统一「知道了」，点击后静默继续
# 0.6.287：切章链路已搬进 xread/session/open_chapter.lua
open_ch = read("xread/session/open_chapter.lua")
assert "ack = true" in open_ch.split("api._beginChapterSwitch = function(self, book, chapters, index)", 1)[1].split("api.openAtChapter = function(self, book, chapters, index, after_open, land)", 1)[0], "切章进度卡未开启 ack"
assert "ack = true" in quick.split("正在切换书源", 1)[1].split("local pos", 1)[0], "切源进度卡未开启 ack"
assert "ack = true" in update.split("正在下载更新包", 1)[1].split("local changed", 1)[0], "更新进度卡未开启 ack"
toast = read("panels/progress_toast")
assert "if ack_only then" in toast and 'text = _("知道了")' in toast, "切章 ack 的静默继续语义未落到 ProgressToast ack_only"

# 4) 首页翻书架：手势覆盖整个内容区，先翻完首页分页再进书架
assert "return self.content_dimen or self.section_dimen" in home_view, "首页翻页手势区未扩到内容区"
assert ('to_shelf first' in home or 'to_shelf direct' in home) and "SHARED.services.shelf.showBookshelf(self, 1, self._shelf_books)" in home, "首页未在第一下滑直接进入完整书架"

# 5) 首页「我的书架」标题行加高并留上下呼吸间距
assert "section_pad_y" in home_view and "section_h = title" in home_view, "标题行未增加上下间距"

# 6) 页脚紧凑高度：压缩容器并记录几何
assert "container_height=%s->%s" in quick, "页脚未压缩容器高度"
assert "footer_geom_after" in quick, "页脚未输出几何诊断日志"

print("ui_224_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.6.224 界面与交互契约未通过"

for f in xread/menus/more.lua xread/panels/more_panel.lua xread/uikit/modal.lua main.lua \
         xread/core/diag.lua xread/menus/test.lua xread/menus/update.lua \
         xread/feature/feature_quick_actions.lua xread/home/home_screen.lua xread/home/home_view.lua; do
    /opt/koreader/lib/koreader/luajit -e "local fn,e=loadfile('$PLUGIN_SRC/$f'); os.exit(fn and 0 or 1)" \
        || fail "$f 语法检查失败"
done

case_finish
