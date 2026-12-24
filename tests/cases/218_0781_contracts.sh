#!/bin/bash
# TC-218 0.7.81 回归：卡片刷新区域必须含左右边框（检查更新关闭后无残影）
# ① Card:_build 用 FrameContainer 实际外框尺寸（含 bordersize）计算 _card_rect。
# ② 模拟器实走：关于本机 → 检查更新 → 关闭结果卡；比较关闭前后卡片区域像素，
#    旧实现两侧各漏 3px 边框会留下两条竖线，必须为 0 残影。
# ③ 版本号推进到 0.7.81。
CASE_ID="218_0781_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-218 0.7.81 检查更新关闭残影回归"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
card = __import__("xread_contract").resolve_path("uikit/dialog_card", root).read_text(encoding="utf-8")
build = card[card.index("function Card:_build"):card.index("function Card:_redrawAfterRebuild")]
assert "self._card_frame:getSize()" in build, "卡片刷新矩形未按 FrameContainer 实际外框计算"
assert "local rw = (ok_frame and frame_size and tonumber(frame_size.w))" in build, "未读取实际外框宽度"
assert "local rw, rh = self.card_w, self._card_h" not in build, "仍在用不含边框的 card_w 计算刷新矩形"
meta = __import__("xread_contract").resolve_path("_meta", root).read_text(encoding="utf-8")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta 不一致"
lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("uikit/dialog_card", "dev/autotest_home_flow.lua", "_meta"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, root)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0781_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.81 契约未通过"

export XREAD_SHOT_PATH="$EMU_LOG_DIR/218_flow.png"
emu_start "home" "about_check_update"
emu_wait_mark "flow=about_check_update done" 150
assert_no_fatal
emu_stop

python3 - "$EMU_LOG_DIR" <<'PY'
import sys
from pathlib import Path
from PIL import Image
d = Path(sys.argv[1])
base_p, card_p, after_p = d / "218_flow_base.png", d / "218_flow_card.png", d / "218_flow_after.png"
for p in (base_p, card_p, after_p):
    assert p.exists() and p.stat().st_size > 5000, f"缺少流程截图: {p.name}"
base = Image.open(base_p).convert("RGB")
after = Image.open(after_p).convert("RGB")
assert base.size == after.size, "关闭前后截图尺寸不一致"
w, h = base.size
diff = 0
# 只看检查更新卡片会覆盖的中部区域；避开顶部时钟与底部书架重排。
for y in range(min(520, h), min(930, h)):
    for x in range(min(130, w), min(940, w)):
        a = base.getpixel((x, y)); b = after.getpixel((x, y))
        if sum(abs(a[i] - b[i]) for i in range(3)) > 80:
            diff += 1
print("218_card_zone_diff=%d" % diff)
assert diff < 20, f"关闭检查更新后卡片区域残留 {diff} 像素（边框残影）"
PY
[ "$?" -eq 0 ] || fail "检查更新关闭后卡片区域存在残影"

case_finish
emu_stop