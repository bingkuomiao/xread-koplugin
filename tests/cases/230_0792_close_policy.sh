#!/bin/bash
# TC-230 0.7.92：插件弹层关闭规则与提示文案契约
# 规则：插件弹出页只能点关闭按钮或弹窗外区域关闭；面板内空白点击不关闭；
#       整屏弹出页（阅读记录）例外，支持点页面空白区域关闭。
CASE_ID="230_0792_close_policy"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-230 插件弹层关闭规则与提示文案契约"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

modal = read("xread/uikit/modal.lua")
tap = modal[modal.index("function Overlay:onTap"):]
assert "rect:contains(pos)" in tap and "request_close()" in tap, \
    "Modal 未按面板矩形判断外部点击"
assert "if rect and rect.w > 0 and rect.h > 0 and rect:contains(pos) then" in tap \
    and "return true" in tap, "Modal 点面板内部空白未吞掉"
assert "fullscreen_blank_close" in modal, "Modal 缺少整屏空白关闭显式例外开关"
assert "function Overlay:onGesture" in modal and "self.ges_events = {}" in modal, \
    "Modal 仍用 Tap 事件广播，会误触子控件 onTap"

stats = read("xread/book/reading_stats.lua")
stap = stats[stats.index("function ReadingStats:onTap"):stats.index("function ReadingStats:onClose")]
assert "self:close()" in stap and "card.dimen:contains" not in stap, \
    "阅读记录整屏页未支持点页面空白关闭"
assert "function ReadingStats:onGesture" in stats and "self.ges_events = {}" in stats, \
    "阅读记录仍用 Tap 事件广播，空白点击会误触页签"
qp = read("xread/reader/quick_panel.lua")
assert "function QuickPanel:onGesture" in qp and "self.ges_events = {}" in qp, \
    "快捷面板仍用 Tap 事件广播，点空白会误触子控件"

srv = read("xread/menus/server.lua")
assert "if pos and card_rect:contains(pos) then" in srv, \
    "书架管理弹窗未区分卡片内外点击"
assert "function DialogClass:onGesture" in srv and "self.ges_events = {}" in srv, \
    "书架管理弹窗仍用 Tap 事件广播，会误触书行"
assert "dialog = DialogClass:new{}" in srv and "else\n            dialog = CenterContainer:new" not in srv, \
    "书架管理在触控-only设备上无法点外部关闭"
assert "当前地址：%1" in srv and "点右上角 ✕ 或弹窗外区域关闭并保存。" not in srv, "地址管理应保留当前地址并去掉最后一行关闭提示"

upd = read("xread/menus/update.lua") + "\n" + read("xread/menus/boot_manage.lua") + "\n" + read("xread/menus/update_jobs.lua")
for token in (
    "选择启动后进入的界面；下次开机生效。",
    "修改后立即生效；我的书架与本地书架同时生效。",
    "无操作达到设定时间后自动休眠；合盖休眠仅在设备支持时可用。",
    "拖动滑块或点击两侧按钮调节前光亮度，点击灯泡可开关前光，立即生效。",
    "从服务器 wallpaper 目录同步屏保图片，并删除本机多余文件。",
    "关于本机 → 检查更新",
):
    assert token in upd, "插件管理提示/错误文案缺失: %s" % token
assert "点右上角 ✕ 或弹窗外区域关闭。" not in upd, "插件管理应去掉最后一行关闭提示"
assert "更多 → 更新 → 本地安装" not in upd, "权限失败提示仍指向不存在的旧菜单路径"

for rel, old, new in (
    ("xread/menus/settings.lua", "点空白处或按返回键关闭并保存；", "点右上角 ✕ 或弹窗外区域关闭并保存；"),
    ("xread/panels/book_settings_panel.lua", "点击选择；点空白处返回。", "点击选择；点右上角 ✕ 或弹窗外区域返回。"),
    ("xread/panels/book_settings_panel.lua", "点空白处或右上角 ✕ 关闭。", "点右上角 ✕ 或页面空白处关闭。"),
    ("xread/feature/feature_home.lua", "点击条目加入书架；点空白处返回。", "点击条目加入书架；点右上角 ✕ 或弹窗外区域返回。"),
):
    text = read(rel)
    assert old not in text and new in text, "%s 关闭提示未更新: %s" % (rel, new)

acct = read("xread/menus/account.lua")
assert "点右上角 ✕ 或弹窗外区域关闭并保存。" not in acct and "点空白处或按返回键关闭并保存。" not in acct, "账号管理应去掉最后一行关闭保存提示"

for rel in (
    "xread/uikit/modal.lua", "xread/book/reading_stats.lua", "xread/menus/server.lua",
    "xread/menus/update.lua", "xread/menus/account.lua", "xread/menus/settings.lua",
    "xread/panels/book_settings_panel.lua", "xread/feature/feature_home.lua",
    "xread/uikit/reader_toolbar.lua",
):
    p = subprocess.run(["/opt/koreader/lib/koreader/luajit", "-e",
                        "assert(loadfile([[%s]]))" % (root / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("close_policy_static=1")
PY
[ "$?" -eq 0 ] || fail "0.7.92 关闭规则静态契约未通过"

emu_start "home" "stats_close_unit"
emu_wait_mark "flow=stats_close_unit done" 60
emu_settle 2
assert_no_fatal
grep -q 'stats_close_show=true' "$EMU_LOG" || fail "阅读记录未显示"
grep -q 'stats_close_blank_closed=true' "$EMU_LOG" || fail "阅读记录点页面空白未关闭"

case_finish
emu_stop