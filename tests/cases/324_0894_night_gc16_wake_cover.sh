#!/bin/bash
# TC-324 0.8.94：夜间真机残影 / 白闪 / 首页不全 / 开合盖休眠 修复契约
# ① 夜间 ui 经 Screen.refreshUIImp 包装临时换 waveform_full(GC16)，走 GC16 PARTIAL 非闪高保真局刷；
# ② 漫画加载牌夜间改走 ui（不再 fast/DU）；
# ③ 夜间休眠/唤醒后首次 full 真实放行做整屏清底，并有 0.8s 兜底；
# ④ 插件管理「开合盖休眠」文案与说明明确合盖休眠 + 开盖自动唤醒，开关控制霍尔传感器双向事件。
CASE_ID="324_0894_night_gc16_wake_cover"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-324 0.8.94 夜间 GC16 / 唤醒清屏 / 开合盖休眠契约"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os
from pathlib import Path
plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

assert os.environ["XREAD_VERSION_LINE"] in read("_meta"), "版本号与 _meta 不一致"

rp = read("uikit/repaint")
for token in (
    "local function install_night_gc16_ui()",
    "screen.refreshUIImp = function(self, x, y, w, h, dither)",
    "self.waveform_ui = self.waveform_full",
    "self.waveform_ui = saved",
    "screen._xread_night_gc16 = true",
    "function M.request_wake_cleanup()",
    "function M.cancel_wake_cleanup()",
    '_wake_cleanup and mode == "full"',
    'M.setDirty("all", "full")',
):
    assert token in rp, "repaint 缺少 0.8.94 契约: %s" % token
assert rp.rindex("install_night_gc16_ui()") > rp.index("UIManager._refresh = function(self, mode, region, dither)"), \
    "GC16 UI 包装必须在夜间刷新降级包装安装后接入"
assert rp.index('if _wake_cleanup and mode == "full" then') < rp.index('if mode == "full" or mode == "partial"'), \
    "唤醒 full 放行必须早于夜间降级"
assert 'if not M.night_eink() then return orig_ui' in rp, "日间不应替换 ui 波形"

cp = read("reader/comic_plate")
assert "local function night_ui()" in cp, "加载牌夜间判定函数缺失"
assert 'UIManager:show(w, "ui")' in cp and 'Repaint.close(w, "ui")' in cp and 'Repaint.setDirty(live, "ui")' in cp, \
    "加载牌夜间未全部走 ui(GC16 PARTIAL)"
assert 'UIManager:show(w, "fast")' not in cp and 'Repaint.close(w, "fast")' not in cp, "加载牌仍残留 fast(DU) 夜间路径"

sl = read("menus/autosleep")
assert "Repaint.request_wake_cleanup()" in sl, "onResume 未请求唤醒整屏清底"
assert "close=sleep open=wake" in sl, "开合盖休眠未声明/记录双向唤醒语义"
assert 'p:onToggleHallSensor(on)' in sl, "开合盖休眠开关未操作霍尔传感器"

bm = read("menus/boot_manage")
assert '_("开合盖休眠")' in bm, "插件管理未改名为「开合盖休眠」"
assert '_("合盖休眠")' not in bm, "插件管理仍残留旧名「合盖休眠」"
assert '开启后合盖自动休眠、开盖自动唤醒' in bm, "开合盖休眠说明未写明开盖自动唤醒"
print("0894_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.8.94 夜间 GC16 / 唤醒 / 开合盖休眠静态契约未通过"

case_finish