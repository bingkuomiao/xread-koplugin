#!/bin/bash
# TC-209 0.7.70 真机六项反馈契约
# ① Wi-Fi 弹窗改「关于本机」同款 InfoPanel 分组卡片；
# ② 正文字体默认 23（设置列表含 23）；
# ③ 测试管理「引擎加载进度」默认隐藏；
# ④ 模态大面板在 PWM/REAGL 墨水屏用 no-merge partial 清底，修复设置弹窗透出正文；
# ⑤ 「我的书架 / 本地书架」第 1 页左箭头可点并回首页；
# ⑥ 0.7.73 起完全回退 Kindle 锁屏/霍尔传感器支持（0.7.70 自动开启与 0.7.72 补丁一并移除）。
CASE_ID="209_0770_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-209 0.7.70 真机六项反馈契约"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess
import sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

# ① Wi-Fi 信息卡改为 InfoPanel 分组卡片
wifi = read("xread/panels/wifi_info.lua")
assert "function M.texts(" in wifi, "Wi-Fi texts 兼容接口被删"
assert "function M.spec(" in wifi, "缺少 InfoPanel spec 组装"
assert "function M.show()" in wifi, "缺少 show"
assert 'require("xread.panels.info_panel")' in wifi, "未引用 info_panel"
assert "InfoPanel.new(M.spec(info)):show()" in wifi, "show 未走 InfoPanel"
assert 'title = _("我的网络")' in wifi, "弹窗标题不是「我的网络」"
for label in ("网络名称", "连接状态", "网络接口", "网络地址", "物理地址"):
    assert '_("%s")' % label in wifi, "缺少 Wi-Fi 字段：%s" % label
assert "MessageBox.show{" not in wifi, "仍走旧的 MessageBox 单段文案"

# ② 默认正文字号 23
font = read("xread/feature/feature_font.lua")
assert "local FONT_SIZE_DEFAULT = 23" in font, "FONT_SIZE_DEFAULT 不是 23"
bsp = read("xread/panels/book_settings_panel.lua")
assert "22, 23, 24" in bsp, "字号预设列表未加入 23"
rt = read("xread/reader/reader_toolbar_ui.lua")
assert rt.count("local font_size = 23") == 2, "工具栏字号兜底未全部改为 23"
qp = read("xread/reader/quick_panel.lua")
assert "font_size = 23" in qp and "font_size or 23" in qp, "快捷面板字号兜底未改为 23"

# ③ 引擎加载进度默认隐藏
fbs = read("xread/feature/feature_book_settings.lua")
assert 'getSetting(self, "open_progress", "hide")' in fbs, "openProgressMode 默认值不是 hide"
assert 'if v ~= "center" then v = "hide" end' in fbs, "openProgressMode 非法值回退不是 hide"
ep = read("xread/uikit/engine_progress.lua")
assert 'local mode = "hide"' in ep, "engine_progress 模块默认不是 hide"
assert 'v = "hide"' in ep, "engine_progress 非法值回退不是 hide"
main = read("main.lua")
assert 'SHARED.services.book_settings.openProgressMode(self)' in main, "main.lua 启动未经 SHARED.services.book_settings.openProgressMode"

# ④ 大面板墨水屏清底刷新（[partial]）并贯穿 show/close/重建
repaint = read("xread/uikit/repaint.lua")
assert "function M.panel_mode()" in repaint, "缺少 Repaint.panel_mode"
assert 'return "[partial]"' in repaint, "panel_mode 墨水屏未返回 [partial]"
assert "widget._xread_refresh_mode" in repaint and "local close_mode = mode or \"ui\"" in repaint, \
    "Repaint.close 未沿用面板模式"
modal = read("xread/uikit/modal.lua")
assert "local panel_mode = opts.show_mode or Repaint.panel_mode()" in modal, "Modal 未取 panel_mode"
assert "d._xread_refresh_mode = panel_mode" in modal, "Modal 未记录面板刷新模式"
assert "show_mode = panel_mode" in modal and "repaint_mode = panel_mode" in modal, "Modal 未用 panel_mode 上屏/标脏"
assert "UIManager:close(d, clean_mode" in modal, "Modal 兜底关闭未用清底模式"
assert 'Repaint.setDirty("all", clean_mode' in modal, "Modal 关闭标脏未用清底模式"
overlay = read("xread/uikit/overlay.lua")
assert "widget._xread_refresh_mode" in overlay, "Overlay.close 未沿用面板模式"
assert 'opts.repaint_mode or "ui"' in overlay, "Overlay.show 未接受 repaint_mode"
for rel in ("xread/panels/book_settings_panel.lua", "xread/menus/cache.lua",
            "xread/menus/server.lua", "xread/menus/settings.lua", "xread/panels/form_panel.lua"):
    s = read(rel)
    assert 'Repaint.close(dialog, "ui")' not in s, "%s 仍显式用 ui 关闭大面板" % rel
    assert 'setDirty("all", "ui")' not in s, "%s 仍显式用 ui 标脏大面板" % rel
for rel in ("xread/panels/book_settings_panel.lua", "xread/menus/cache.lua",
            "xread/menus/settings.lua", "xread/panels/form_panel.lua"):
    assert "Repaint.panel_mode()" in read(rel), "%s 重建未用 panel_mode" % rel

# ⑤ 书架第 1 页左箭头回首页
fsv = read("xread/uikit/full_shelf_view.lua")
assert "self.page > 1" in fsv and 'type(self.opts and self.opts.on_swipe_back) == "function"' in fsv, \
    "full_shelf_view 未把回首页回调算作左箭头可用"
assert "{ can_prev = can_prev }" in fsv, "Pager.footer 未收到 can_prev 覆盖"
assert "self._footer = footer" in fsv, "未记录 footer 供验收"
flows = read("dev/autotest_flows.lua")
assert "footer_prev=" in flows and "left_btn.callback" in flows, "shelf_footer_cycle 未校验左箭头回调"

# ⑥ 0.7.73 完全回退 Kindle 锁屏/霍尔传感器支持：插件不得再触碰原生传感器开关
for token in ("ensureKindleCoverEvents", "hasHallSensor", "kindle_hall_effect_sensor_enabled",
              "onToggleHallSensor", "kindle_cover_safe_072", "kindle_cover",
              "feature_kindle_cover"):
    assert token not in main, "main.lua 仍残留 Kindle 锁屏/霍尔代码: %s" % token

# 依赖边棘轮（58）与生产行数棘轮（78）
assert "xread.feature.feature_kindle_cover" not in main, "不应新增 feature_kindle_cover 依赖边"

# 语法校验
lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/panels/wifi_info.lua", "xread/feature/feature_font.lua",
            "xread/panels/book_settings_panel.lua", "xread/reader/reader_toolbar_ui.lua",
            "xread/reader/quick_panel.lua", "xread/feature/feature_book_settings.lua",
            "xread/uikit/engine_progress.lua", "xread/uikit/repaint.lua",
            "xread/uikit/modal.lua", "xread/uikit/overlay.lua",
            "xread/menus/cache.lua", "xread/menus/server.lua",
            "xread/menus/settings.lua", "xread/panels/form_panel.lua",
            "xread/uikit/full_shelf_view.lua",
            "main.lua", "dev/autotest_flows.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)

print("0770_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.70 契约未通过"

case_finish