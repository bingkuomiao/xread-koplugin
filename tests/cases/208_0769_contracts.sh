#!/bin/bash
# TC-208 0.7.69 Wi-Fi 弹窗左对齐 / 弹窗文字纯黑 / 正文页脚间距与隐藏回收契约
CASE_ID="208_0769_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-208 0.7.69 Wi-Fi 弹窗 / 弹窗文字 / 页脚间距契约"

python3 - "$PLUGIN_SRC" <<'PY'
import re, sys, subprocess
from pathlib import Path
root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

def chunk(s, start, end, from_start=0):
    i = s.index(start, from_start)
    j = s.index(end, i)
    return s[i:j]

# 1) Wi-Fi 弹窗：标题「我的网络」+ 0.7.70 起走 InfoPanel 分组卡片（与关于本机一致）
wifi = read("xread/panels/wifi_info.lua")
assert '_("我的网络")' in wifi, "Wi-Fi 弹窗标题不是「我的网络」"
assert '"Wi-Fi 信息"' not in wifi, "Wi-Fi 弹窗仍残留旧标题"
assert "require(\"xread.panels.info_panel\")" in wifi and "InfoPanel.new(M.spec(info)):show()" in wifi, \
    "Wi-Fi 弹窗未走 InfoPanel 分组卡片"
assert 'title = _("网络信息")' not in wifi, "0.7.71 起 Wi-Fi 弹窗不应再有网络信息分组标题"
mb = read("xread/panels/message_box.lua")
assert "left_align = opts.left_align == true" in mb, "MessageBox 未透传 left_align"
card = read("xread/uikit/dialog_card.lua")
assert 'local LeftContainer = require("ui/widget/container/leftcontainer")' in card, "Card 未引入 LeftContainer"
assert "left_align = false" in card, "Card 缺少 left_align 默认值"
assert 'align = self.left_align and "left" or "center"' in card, "Card 未按 left_align 切换左对齐"
assert "LeftContainer:new{" in card and "tw:getSize().h" in card, "Card 左对齐行未包裹 LeftContainer"

# 2) 所有弹窗非提示类文字纯黑（提示/说明文字仍可灰）
fp = read("xread/panels/form_panel.lua")
row = chunk(fp, "local function makeFieldRow", "function FieldRow:onTap")
assert "fgcolor = Blitbuffer.COLOR_BLACK" in row, "账号/地址表单标签未改纯黑"
assert not re.search(r"fgcolor\s*=\s*Blitbuffer\.COLOR_GRAY", row), "账号/地址表单标签仍是灰色"

mbld = read("xread/panels/menu_builder.lua")
gt = chunk(mbld, "function B.group_title", "--- 卡片内行与行之间")
assert "fgcolor = Blitbuffer.COLOR_BLACK" in gt, "菜单分组标题未改纯黑"
assert not re.search(r"fgcolor\s*=\s*Blitbuffer\.COLOR_GRAY", gt), "菜单分组标题仍是灰色"
pr = chunk(mbld, "function ParamRow:init", "function ParamRow:onTap")
assert re.search(r"fgcolor\s*=\s*Blitbuffer\.COLOR_BLACK", pr), "参数行取值未改纯黑"
assert not re.search(r"fgcolor\s*=\s*Blitbuffer\.COLOR_GRAY", pr), "参数行取值仍是灰色"

for rel in ("xread/menus/settings.lua", "xread/panels/book_settings_panel.lua"):
    s = read(rel)
    assert "title = { color = Blitbuffer.COLOR_BLACK" in s, "%s 分组标题未改纯黑" % rel
    assert "value = { color = Blitbuffer.COLOR_BLACK" in s, "%s 取值未改纯黑" % rel
    assert "title = { color = Blitbuffer.COLOR_GRAY" not in s, "%s 分组标题仍是灰色" % rel
    assert "value = { color = Blitbuffer.COLOR_GRAY" not in s, "%s 取值仍是灰色" % rel

cache = read("xread/menus/cache.lua")
i = cache.index("local detail_tw = TextWidget:new{")
assert "fgcolor = Blitbuffer.COLOR_BLACK" in cache[i:i + 400], "缓存占用明细未改纯黑"
assert "fgcolor = Blitbuffer.COLOR_GRAY_5" not in cache, "缓存占用明细仍是灰色"
assert "title = { color = Blitbuffer.COLOR_BLACK" in cache, "缓存分组标题未改纯黑"

upd = read("xread/menus/update.lua") + read("xread/menus/update_about.lua") + read("xread/menus/boot_manage.lua")
assert "title = { color = Blitbuffer.COLOR_BLACK" in upd, "开机管理分组标题未改纯黑"
assert "title = { color = Blitbuffer.COLOR_GRAY" not in upd, "开机管理分组标题仍是灰色"

srv = read("xread/menus/server.lua")
assert "fgcolor = self.checked and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_GRAY" not in srv, "书架管理勾选符号仍有灰色"
assert "face = face_row, fgcolor = Blitbuffer.COLOR_BLACK" in srv, "书架管理页码未改纯黑"

tst = read("xread/menus/test.lua")
assert "local HINT_FG = Blitbuffer.COLOR_BLACK" in tst, "测试管理状态/级别仍用灰色"
assert "fgcolor = Blitbuffer.COLOR_GRAY," not in tst, "测试管理日志路径仍是灰色"

qp = read("xread/reader/quick_panel.lua")
counter = chunk(qp, "local counter = TextWidget:new{", "local close_w")
assert "fgcolor = Blitbuffer.COLOR_BLACK" in counter, "快捷面板页码未改纯黑"
assert not re.search(r"fgcolor\s*=\s*Blitbuffer\.COLOR_GRAY", counter), "快捷面板页码仍是灰色"
assert 'textBox("−", scaled(20), Blitbuffer.COLOR_BLACK' in qp, "字号减号仍是灰色"
assert 'textBox("+", scaled(20), Blitbuffer.COLOR_BLACK' in qp, "字号加号仍是灰色"

# 3) 页脚：离底边留白、正文贴近页码、隐藏回收整块页脚空间
ft = read("xread/quick/footer.lua")
assert "footer.reclaim_height = orig.reclaim_height == true" in ft, "关闭书时未还原 reclaim_height"
assert "local FOOTER_BOTTOM_PAD = 8" in ft, "页脚底部留白未设"
assert "footer.bottom_padding = Screen:scaleBySize(FOOTER_BOTTOM_PAD)" in ft, "页脚 bottom_padding 未生效"
assert "local footer_visible = SHARED.services.settings_log.getSetting(self, \"reader_footer\", \"1\") ~= \"0\"" in ft, "未按 reader_footer 判定页脚可见性"
assert "footer.settings.reclaim_height = not footer_visible" in ft, "未在隐藏页脚时开启 reclaim_height"
assert "footer.reclaim_height = not footer_visible" in ft, "未同步实例 reclaim_height"
assert "local want_b = footer_visible and 2 or 5" in ft, "正文底边距未按页脚显隐收紧"
assert "SetPageMargins" in ft, "隐藏/显示页脚后未重算页面边距"
assert "c.b_page_margin = 10" not in ft, "仍残留旧的固定 b_page_margin=10 路径"
assert "container_height=%s->%s" in ft and "footer_geom_after" in ft, "页脚几何日志锚点缺失"

# 语法校验
lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/panels/wifi_info.lua", "xread/panels/message_box.lua", "xread/uikit/dialog_card.lua",
            "xread/panels/form_panel.lua", "xread/panels/menu_builder.lua",
            "xread/menus/settings.lua", "xread/panels/book_settings_panel.lua",
            "xread/menus/cache.lua", "xread/menus/update.lua", "xread/menus/server.lua",
            "xread/menus/test.lua", "xread/reader/quick_panel.lua", "xread/quick/footer.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0769_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.69 契约未通过"

case_finish