#!/bin/bash
# TC-258 0.8.21：真机反馈七项（设备信息/书源确认与本地隐藏/首页纯黑与字号/前光胖灯泡/目录深色/亮度灯泡开关）
CASE_ID="258_0821_ui_feedback"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-258 0.8.21 真机反馈七项"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, re, subprocess
from pathlib import Path

plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

assert __import__("os").environ["XREAD_VERSION_LINE"] in read("_meta.lua"), "版本号与 _meta.lua 不一致"

# 1) 关于本机：英文 Kindle 标签改为设备信息 / 设备固件
upd = read("xread/menus/update.lua") + read("xread/menus/boot_manage.lua") + read("menus/update_about")
for label in ("设备信息", "设备固件", "屏幕信息"):
    assert f'label = _("{label}")' in upd, f"关于本机缺「{label}」行"
assert "Kindle 型号" not in upd and "Kindle 固件" not in upd, "关于本机仍残留 Kindle 标签"
dev = read("menus/updater") + read("menus/updater_package")
assert "非 Kindle" not in dev, "非 Kindle 设备仍显示英文 Kindle 文案"

# 2/3) 书源：按钮改名、确认弹窗、忽略/切换、本地书隐藏并拦截
ops = read("xread/quick/reading_ops.lua")
assert "local LocalUtil = env.LocalUtil" in ops, "reading_ops 未注入 LocalUtil"
sw = ops[ops.index("function api.switchBookSource(self"):ops.index("function doSwitchBookSource(self)")]
assert 'title = _("切换书源")' in sw, "换源确认弹窗标题不对"
assert 'ok_text = _("切换")' in sw and 'cancel_text = _("忽略")' in sw, "换源确认弹窗按钮不对"
assert "当前书源" in sw and "当前阅读" not in sw, "换源确认弹窗未只保留当前书源"
assert "最多尝试 5 个启用文字书源查找本书并定位当前章节" in sw, "换源提示未精简"
assert "本地书籍不支持切换书源" in sw, "换源入口未拦截本地书"
assert "doSwitchBookSource(self)" in sw, "确认后未执行换源"
now = ops[ops.index("function doSwitchBookSource(self)"):]
assert 'ProgressToast.show(T(_("正在切换书源' in now, "换源进度提示被破坏"
assert "ack = true" in now[now.index("正在切换书源"):now.index("local pos")], "换源进度卡缺少 ack 按钮契约"
assert "本地书籍不支持切换书源" in now, "换源执行函数未本地书兜底"

lu = read("xread/core/local_util.lua")
assert "local function isLocalBook(book, local_reading)" in lu and "M.isLocalBook = isLocalBook" in lu, "本地书识别未收口"
ui = read("xread/reader/reader_toolbar_ui.lua")
assert "is_local_book = LocalUtil.isLocalBook(book, SHARED and SHARED.local_reading)" in ui, "正文工具栏未识别本地书"
assert 'icon = "sync", label = _("书源"), enabled = not is_local_book' in ui, "本地书书源按钮未保留并置灰"
assert "if not is_local_book then\n        device_actions" not in ui, "本地书仍在隐藏书源入口"
assert 'label = _("切换")' not in ui, "工具栏仍残留切换标签"

# 4) 首页：灰字统一纯黑；hero 详情与简介字号放大
cards = read("xread/home/cards.lua")
hero_cards = read("xread/home/cards_hero.lua")
cards_all = cards + hero_cards
assert "muted     = Blitbuffer.COLOR_BLACK" in cards, "首页辅助信息未改纯黑"
for old in ("COLOR_GRAY_2 }", "COLOR_GRAY_3 }", "fgcolor=Blitbuffer.COLOR_GRAY_3", "COLOR_BLACK or Blitbuffer.COLOR_DARK_GRAY"):
    assert old not in cards_all, f"首页仍有灰字：{old}"
for row in ("author_line", "origin_line", "latest_line", "progress_line", "last_chap_line"):
    assert f"{{ text = {row}, fgcolor = Blitbuffer.COLOR_BLACK }}" in hero_cards, f"hero 详情 {row} 未改纯黑"
lay = read("xread/home/layout.lua") + read("home/layout_dashboard")
assert "COLOR_GRAY_2" not in lay and "COLOR_GRAY_3" not in lay and "COLOR_GRAY_6" not in lay, "首页布局仍有灰字"
assert "fgcolor = Blitbuffer.COLOR_BLACK" in lay, "首页时钟/周历未改纯黑"
tok = read("xread/uikit/tokens.lua")
def role_num(name):
    m = re.search(r'\["' + re.escape(name) + r'"\] = \{"smallinfofont", ([\d.]+),', tok)
    assert m, f"缺少字号角色 {name}"
    return float(m.group(1))
assert role_num("hero.info") >= 11.0, "hero 详情字号未放大"
assert role_num("hero.info_mini") >= 10.2, "hero 详情小屏字号未放大"
assert role_num("hero.intro") >= 11.4, "hero 简介字号未放大"
assert 'face = Tokens.tf("hero.intro")' in hero_cards, "hero 简介未使用独立放大字号"

# 5) 前光图标：胖灯泡、无斜线、开有光芒关为普通灯泡
fl = read("resources/icons/xread/frontlight.svg")
fl_on = read("resources/icons/xread/frontlight-on.svg")
fl_off = read("resources/icons/xread/frontlight-off.svg")
assert fl == fl_off, "frontlight.svg 未同步为关闭态普通灯泡"
assert fl_on != fl_off, "前光开/关图标仍相同"
for name, svg in (("frontlight", fl), ("frontlight-on", fl_on), ("frontlight-off", fl_off)):
    assert "M4 4 20 20" not in svg, f"{name} 仍有斜线"
    assert "a6.7 6.7" in svg, f"{name} 灯泡未加胖"
assert "M12 1.2v1.3" in fl_on, "前光开启态缺少光芒"
assert "M12 1.2v1.3" not in fl_off, "前光关闭态不应有光芒"

# 6) 目录页：右上角章节数与左栏作者/已读章节数字加深
cat = read("xread/book/catalog_view.lua")
for marker in ("count_widget = TextWidget:new", "author_widget = TextWidget:new", "progress_widget = TextWidget:new"):
    seg = cat[cat.index(marker):]
    seg = seg[:seg.index("}", seg.index("fgcolor"))]
    assert "fgcolor = Blitbuffer.COLOR_BLACK" in seg, f"目录 {marker} 仍为浅灰"

# 7) 插件管理亮度灯泡可点击开关，图标与正文工具栏统一
tb = read("xread/uikit/reader_light_control.lua")
lc = tb[tb.index("function M.buildLightControl"):]
assert "on_toggle" in lc and "TapBox:new" in lc, "亮度灯泡未接入点击切换"
assert "Ui.set_icon(bulb_align" in lc and "frontlight-on" in lc and "frontlight-off" in lc, "亮度灯泡未随状态切换图标"
assert "control.active" in lc and "control.icon_key" in lc, "亮度控件未暴露开关态"
assert "active = light ~= nil and light.on == true" in upd, "插件管理未传入前光当前开关态"
assert "on_toggle = function()" in upd and "Frontlight.frontlight_toggle()" in upd, "插件管理灯泡未调用前光开关"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/core/local_util.lua", "xread/quick/reading_ops.lua",
            "xread/reader/reader_toolbar_ui.lua", "xread/uikit/reader_toolbar.lua",
            "xread/menus/update.lua", "xread/menus/updater.lua",
            "xread/home/cards.lua", "xread/home/cards_hero.lua", "xread/home/layout.lua",
            "xread/uikit/reader_light_control.lua",
            "xread/uikit/tokens.lua", "xread/book/catalog_view.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (plugin / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("ui_feedback_0821=1 items=7")
PY
[ "$?" -eq 0 ] || fail "0.8.21 真机反馈七项契约未通过"

case_finish
