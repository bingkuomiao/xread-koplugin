#!/bin/bash
# TC-260 0.8.22：真机反馈八项（屏幕信息/本地书源置灰/换源精简/知道了即时关闭/书架数量灰色/本周阅读竖条/段落缩进自动纠正/目录翻页方向）
CASE_ID="260_0822_feedback"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-260 0.8.22 真机反馈八项"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path

plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

assert __import__("os").environ["XREAD_VERSION_LINE"] in read("_meta"), "版本号与 _meta 不一致"

# 1) 关于本机：屏幕分辨率 -> 屏幕信息
upd = read("menus/update") + read("menus/update_about")
assert 'label = _("屏幕信息")' in upd and 'label = _("屏幕分辨率")' not in upd, "关于本机屏幕标签未改为屏幕信息"

# 2) 本地书仍显示书源，且与前光一样置灰不可用
ui = read("reader/reader_toolbar_ui")
assert 'icon = "sync", label = _("书源"), enabled = not is_local_book' in ui, "本地书书源未保留并置灰"
assert "if not is_local_book then\n        device_actions" not in ui, "本地书仍在隐藏书源入口"
assert "if not is_local_book then SHARED.services.reading_ops.switchBookSource(self) end" in ui, "本地书书源回调缺少兜底"
assert "enabled = light ~= nil" in ui, "前光置灰契约被破坏"

# 3) 换源确认弹窗：去掉当前阅读行并精简提示
ops = read("quick/reading_ops")
sw = ops[ops.index("function api.switchBookSource(self"):ops.index("function doSwitchBookSource(self)")]
assert "当前阅读" not in sw, "换源确认弹窗仍显示当前阅读行"
assert 'local msg = origin_name ~= "" and T(_("当前书源：%1"), origin_name)' in sw, "当前书源行丢失"
assert "最多尝试 5 个启用文字书源查找本书并定位当前章节，未找到则保留当前书源。" in sw, "换源提示未精简"

# 4) 「知道了」点击立即关闭，不走 0.18s 延时定时器
pt = read("panels/progress_toast")
assert '{ text = _("知道了"), bold = true, immediate = true }' in pt, "知道了按钮未启用即时关闭"
dc = read("uikit/dialog_card")
assert "immediate = false," in dc and "immediate = btn.immediate == true" in dc, "CardButton 缺少即时回调字段"
assert "immediate = btn.immediate == true" in dc, "按钮 immediate 未传入 CardButton"
assert "if btn.immediate then UIManager:forceRePaint() end" not in dc, "即时关闭不应额外强制重绘，避免一次点击多次刷新"
tap = dc[dc.index("function CardButton:onTap()"):dc.index("local Divider = Widget:extend")]
assert "if btn.immediate then UIManager:forceRePaint() end" not in dc, "即时关闭不应额外强制重绘，避免一次点击多次刷新"
assert "BTN_PRESS_FEEDBACK_DELAY" not in tap and "Timer.fire(" not in tap, "弹窗按钮仍有固定延迟"
assert tap.index("setPressed(true)") < tap.index("Safe.safe(cb)") < tap.index("host._button_pressed = false"), \
    "按钮按下反馈/同步回调/解锁顺序异常"

# 5) 首页「我的书架 共 N 本」数量小字恢复灰色，与本地书架一致
cards = read("home/cards") + read("home/cards_hero")
seg = cards[cards.index("local function section_header"):cards.index("local function notice_strip")]
assert 'face = Tokens.tf("list.meta"), fgcolor = Blitbuffer.COLOR_GRAY_6' in seg, "我的书架数量小字未恢复灰色"
assert "muted     = Blitbuffer.COLOR_BLACK" in cards, "首页其它辅助信息纯黑回退"
full = read("uikit/full_shelf_view")
assert 'face = Tokens.tf("list.header_count"), fgcolor = Blitbuffer.COLOR_GRAY_6' in full, "本地书架数量灰色基准被破坏"

# 6) 仪表盘「本周阅读」前加与 hero 最近阅读一致的黑块竖条
lay = read("home/layout") + read("home/layout_dashboard")
dash_src = read("home/layout_dashboard")
dash = dash_src[dash_src.index("local function dashboard_stats_card"):]
assert "local caption_widget" in dash and "caption_text = TextWidget:new" in dash, "本周阅读标题未改为带图标行"
assert "background = Blitbuffer.COLOR_GRAY_4" in dash, "本周阅读竖条颜色未与最近阅读一致"
assert "local mark_w = UiScale.dp(3, 2, 4)" in dash and "local mark_h = UiScale.dp(10, 9, 13)" in dash, "本周阅读竖条尺寸未对齐最近阅读"
assert "if available then" in dash, "无数据时本周阅读不应显示竖条"
hero = cards[cards.index("eyebrow_row = HorizontalGroup:new"):cards.index("recent_label = eyebrow_row")]
assert "background = INK.current" in hero and "current   = Blitbuffer.COLOR_GRAY_4" in cards, "最近阅读竖条基准改变"
assert "local mark_w = UiScale.dp(3, 2, 4)" in cards and "local mark_h = UiScale.dp(10, 9, 13)" in cards, "最近阅读竖条尺寸基准改变"

# 7) 段落缩进自动纠正：HTML 段落统一由 CSS 2em 控制，源文本自带的半角/全角缩进先剔除
lu = read("core/local_util")
assert "local function trimUnicodeSpaces(s)" in lu, "缺少段首空白自动纠正函数"
assert "line = trimUnicodeSpaces(line)" in lu, "textToHtmlParas 未调用段首空白自动纠正"
assert "p { text-indent: 2em; margin: 0; }" in lu, "统一 2em 段落缩进 CSS 被破坏"
fbs = read("feature/feature_book_settings")
assert "para_indent" not in fbs and "p { text-indent: 0 !important; }" not in fbs, "段落缩进开关逻辑应彻底移除"

# 8) 目录管理设置：正文设置新增「目录管理」区域与两种方向（radio 样式），目录滑动按设置执行
bsp = read("panels/book_settings_panel")
assert 'groupTitle(_("目录管理"))' in bsp, "设置页缺少目录管理区域"
for txt in ('_("上滑翻页")', '_("下滑翻页")'):
    assert txt in bsp, f"缺少目录管理选项文案：{txt}"
assert 'setLabel((up and "● " or "○ ") .. _("上滑翻页"))' in bsp, "目录管理首行选中态未更新"
assert 'setLabel((not up and "● " or "○ ") .. _("下滑翻页"))' in bsp, "目录管理次行选中态未更新"
assert "setSelected(up)" in bsp and "setSelected(not up)" in bsp, "目录管理选中行未同步灰底"
assert 'saveSetting(self, "catalog_swipe", mode)' in bsp, "目录管理设置未持久化"
cv = read("book/catalog_view")
assert "swipe_reverse = false" in cv, "CatalogView 缺少目录反向滑动开关"
assert 'if self.swipe_reverse == true then step = -step end' in cv, "目录滑动未按方向设置计算翻页"
hc = read("host/catalog")
assert 'getSetting(self, "catalog_swipe", "up_prev")' in hc and '== "down_prev"' in hc, "目录页打开时未读取目录翻页设置"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("menus/update", "reader/reader_toolbar_ui",
            "uikit/reader_toolbar", "quick/reading_ops",
            "panels/progress_toast", "uikit/dialog_card",
            "home/cards", "home/cards_hero", "home/layout",
            "uikit/reader_light_control",
            "core/local_util", "panels/book_settings_panel",
            "book/catalog_view", "host/catalog", "_meta"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)

# 7) 运行时验证：从源码提取 trimUnicodeSpaces，确认全角/半角/过多缩进均被清理
import tempfile
lua7 = '''
local src = io.open(arg[1], "r"):read("*a")
local a = src:find("local WS_ASCII", 1, true)
local b = src:find("local function textToHtmlParas", a, true)
assert(a and b, "无法截取 trimUnicodeSpaces")
local fn = assert(loadstring(src:sub(a, b - 1) .. " return trimUnicodeSpaces"))()
assert(fn("　　全角缩进") == "全角缩进", "全角缩进未清理")
assert(fn("    半角缩进") == "半角缩进", "半角缩进未清理")
assert(fn("　单全角缩进") == "单全角缩进", "过少全角缩进未清理")
assert(fn("\\t制表符缩进") == "制表符缩进", "制表符缩进未清理")
assert(fn("\\226\\128\\131em 空格") == "em 空格", "em 空格未清理")
assert(fn("\\227\\128\\128\\227\\128\\128过多缩进") == "过多缩进", "过多缩进未清理")
assert(fn("无缩进") == "无缩进", "无缩进段落被改动")
assert(fn("\\194\\160NBSP") == "NBSP", "NBSP 未清理")
print("trim_runtime_ok")
'''
# 8) 运行时验证：从真实 CatalogView:onCatalogSwipe 源码验证两种方向翻页结果
lua8 = '''
local src = io.open(arg[1], "r"):read("*a")
local a = src:find("function CatalogView:onCatalogSwipe", 1, true)
local b = src:find("function CatalogView:paintTo", a, true)
assert(a and b, "无法截取 onCatalogSwipe")
local ns = {CatalogView = {}}
local holder = assert(loadstring("local CatalogView = ...; " .. src:sub(a, b - 1) .. "; return CatalogView"))(ns.CatalogView)
local function run(reverse, dir, page)
    local got
    local v = { page = page, page_count = 5, swipe_reverse = reverse,
        onPageChanged = function(self, np) self.page = np; got = np end }
    holder.onCatalogSwipe(v, nil, {direction = dir})
    return got
end
assert(run(false, "north", 3) == 2, "默认上划应到上一页")
assert(run(false, "south", 3) == 4, "默认下划应到下一页")
assert(run(true, "north", 3) == 4, "反序上划应到下一页")
assert(run(true, "south", 3) == 2, "反序下划应到上一页")
assert(run(false, "north", 1) == nil, "首页上划不应越界")
assert(run(true, "south", 1) == nil, "反序首页下划不应越界")
print("catalog_swipe_runtime_ok")
'''
with tempfile.TemporaryDirectory() as td:
    for name, code, rel in (("trim7.lua", lua7, "core/local_util"),
                            ("swipe8.lua", lua8, "book/catalog_view")):
        tp = os.path.join(td, name)
        Path(tp).write_text(code, encoding="utf-8")
        p = subprocess.run([lj, tp, str(__import__("xread_contract").resolve_path(rel, plugin))], capture_output=True, text=True)
        assert p.returncode == 0, "运行时校验失败 %s: %s %s" % (rel, p.stdout, p.stderr)

print("feedback_0822=1 items=8")
PY
[ "$?" -eq 0 ] || fail "0.8.22 真机反馈八项契约未通过"

case_finish