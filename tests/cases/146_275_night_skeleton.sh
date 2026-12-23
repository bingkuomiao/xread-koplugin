#!/bin/bash
# TC-146 0.6.275 #3：首页切昼夜不能闪「阅读X 正在恢复书架…」整页骨架
CASE_ID="146_275_night_skeleton"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-146 0.6.275 昼夜切换骨架屏契约"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta.lua")
ver = meta.split('version = "')[1].split('"')[0]
assert tuple(int(x) for x in ver.split(".")) >= (0, 6, 275), f"版本号低于 0.6.275：{ver}"

feat = read("xread/feature/feature_home.lua")
# 定位首页「夜晚」按钮回调
i = feat.index('label = _("夜晚")')
blk = feat[i:i + 1400]
assert "Night.toggleNightMode(self, { defer_commit = true })" in blk, "夜晚按钮没有延迟统一重绘"
night = read("xread/reader/reader_night.lua")
assert "function M.toggleNightMode(self, opts)" in night, "夜间切换未支持延迟提交"
assert "opts.defer_commit" in night, "夜间切换未按 defer_commit 跳过立即重绘"
assert "_home_skip_skeleton = true" in blk, "切昼夜重建首页没有跳过骨架的标志"
assert "UIManager:close(self._home_view)" not in blk, \
    "切昼夜仍在先关首页（会掉进骨架分支，闪一页正在恢复书架）"
assert "_home_view = nil" not in blk, "切昼夜仍在置空首页实例"

home = read("xread/home/home_screen.lua")
assert "if not self._home_view and not self._home_skip_skeleton" in home, \
    "骨架分支的进入条件被改动"
# showHome 自己要在建新首页前收掉旧首页（单实例：旧页留屏直到新页就绪）
assert "if self._home_view and not self._home_view._miu_closed then" in home, \
    "showHome 不再自己收旧首页，切昼夜会出现空白帧"
assert "api.showHome = function(self, page)" in home, "缺少 showHome"

print("contracts OK: 3 已落地")
PY

[ $? -eq 0 ] || fail "0.6.275 契约不满足"

# ---- 运行时：带 skip 标志重建首页 → 骨架屏一次都不许挂 ----
EMU_TIMEOUT=300 emu_start "home" "home_night_switch_unit"
emu_wait_mark "flow=home_night_switch_unit done" 150 || fail "没有昼夜切换单元输出"
emu_settle 1
assert_no_fatal

line=$(grep -m1 'home_night_switch_unit done' "$EMU_LOG" 2>/dev/null)
if [ -z "$line" ]; then
    fail "缺少 home_night_switch_unit 结果行"
fi
log "  $line"
echo "$line" | grep -q 'verdict=PASS' || fail "昼夜切换单元未通过"
echo "$line" | grep -q 'skeleton_new=0' || fail "重建首页时仍挂了骨架屏"
echo "$line" | grep -q 'alive=true' || fail "重建后首页实例不存在"

case_finish
