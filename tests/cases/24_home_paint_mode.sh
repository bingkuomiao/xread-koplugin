#!/bin/bash
# TC-24 返回首页不再整屏 full（0.6.195）
# 背景：阅读页点「首页」回插件首页时，HomeView.show 之后（unpark/尺寸重建等）会走整屏 full，
#       SDL/桌面上是一次整窗重画，会白闪、鼠标指针在那几帧看不见（用户反馈）。
# 修复：非 e-ink 统一降成 ui（Repaint.full_mode()），并打印 [XRead][HomePaint] mode=...
# 断言：回首页后日志出现 HomePaint mode=ui，且其后不再出现整屏 full 波形。
CASE_ID="24_home_paint_mode"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-24 返回首页刷新模式"

# 0.7.11 静态契约：阅读中后台刷新首页不得重建并盖住阅读器。
# 真机日志 19:52:53 点封面开书已成功（open_path=show → reader_ready → open_done），
# 19:52:54 一次后台首页重建（HomePaint gen=2、hero 进度 0%→3%）把首页压在阅读器上，
# 用户看到「点封面没进书、hero 卡片却更新了」。两个静默重建入口必须有阅读态守卫。
python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
s = (__import__("xread_contract").resolve_path("feature/feature_home", sys.argv[1])).read_text(encoding="utf-8")
guard = 'if self._opening_book or SHARED.session:get("open_path") then return end'
for name, marker in (("rebuildHomeNow", "api.rebuildHomeNow = function(self)"),
                     ("refreshHomeIfOpen", "api.refreshHomeIfOpen = function(self)")):
    body = s.split(marker, 1)[-1].split("function XRead:", 1)[0]
    if guard not in body:
        print("FAIL: " + name + " 缺阅读态守卫")
        raise SystemExit(1)
print("OK")
PY
[ "$?" -eq 0 ] || fail "首页静默重建入口缺阅读态守卫"

emu_start "open" "home_btn"
emu_wait_mark "flow=home_btn done" 150
assert_no_fatal

sleep 6
grep -qF '[XRead][HomePaint]' "$EMU_LOG" || fail "没有 HomePaint 日志（返回首页没重建上屏）"
grep -qF '[XRead][HomePaint] mode=ui' "$EMU_LOG" || fail "模拟器上首页上屏应为 mode=ui（整屏 full 会白闪遮指针）"

# 首页上屏之后：插件自身的整屏刷新必须都是 ui。
# 允许最多 1 次 full —— 那是 KOReader 关书后新起 FileManager 实例的 core 行为
# （SDL 下 FM show 走 full 波形），插件无法替它决定；≥2 次说明插件还在补 full。
line=$(grep -nF '[XRead][HomePaint]' "$EMU_LOG" | tail -1 | cut -d: -f1)
if [ -n "$line" ]; then
    fulls=$(tail -n +"$line" "$EMU_LOG" | grep -c 'mode = "full"' || true)
    log "  full refreshes after home paint: ${fulls}"
    [ "${fulls:-0}" -ge 2 ] && fail "首页上屏后出现 ${fulls} 次整屏 full（插件仍在校正刷，会白闪）"
fi

grep -F '[XRead][HomePaint]' "$EMU_LOG" | sed -n '1,4p' | tee -a "$CASE_LOG"
case_finish
emu_stop
