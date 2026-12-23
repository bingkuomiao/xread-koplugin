#!/bin/bash
# TC-188 0.7.20 端到端首帧埋点（性能分析 P2）
# 目的：把「点击 → 用户真正看到首帧」变成可验收的数字，而不是 setDirty 发起刷的时刻。
# 契约：
#   ① Repaint 提供上屏完成钩子（包在 UIManager._repaint 上，冻结期不算上屏）；
#   ② 首帧收口挂在这一帧整屏全刷之后，且 finish 在钩子回调里；
#   ③ 开书入口起 first_frame，并记录 cached_first / sync_on_open / comic / cloud_ms；
#   ④ 同章去重早退也要收口（0.6.170 起的 return 排在 finish 之前，双击会漏配）；
#   ⑤ 预取落盘等待进 e2e（prefetch_ms）。
CASE_ID="188_first_frame_metrics"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-188 首帧埋点：点击→上屏"

if PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, sys
from pathlib import Path
root = Path(os.environ["PLUGIN_SRC"])

def read(rel): return __import__("xread_contract").read_text(rel, root)

def check(cond, msg):
    if not cond:
        print("FAIL: " + msg)
        sys.exit(1)

# ① repaint 钩子：必须包在 UIManager._repaint 上，且冻结期（_repaint 被短路）不算上屏
rp = read("xread/uikit/repaint.lua")
check("function M.on_after_paint(cb)" in rp, "repaint 没有上屏完成钩子 on_after_paint")
check(("UIManager._repaint = function(...)" in rp) or ("UIManager._repaint = wrapper" in rp),
      "钩子没有包在 UIManager._repaint 上")
seg = rp[rp.index("local function installAfterPaintHook()"):]
seg = seg[:1200]
check("local frozen = _freeze.active" in seg, "钩子没取冻结状态")
check("if frozen or #_after_paint == 0 then return end" in seg,
      "冻结期的刷新被当成上屏（会量出假首帧）")

# ② 首帧收口：必须在整屏全刷之后注册，且 finish 写在回调里
fo = read("xread/feature/feature_open_html.lua")
check("Repaint.on_after_paint(" in fo, "首帧收口没挂 on_after_paint")
i_full = fo.index("Repaint.resume_render(freeze_gen)")
i_hook = fo.index("Repaint.on_after_paint(")
check(i_hook > i_full, "首帧钩子必须挂在这一帧全刷之后")
seg = fo[i_hook:i_hook + 1200]
check('Perf.finish("first_frame"' in seg, "收口里没有 finish(first_frame)")
check("Repaint.on_after_paint" not in fo[:i_full], "首帧钩子不得出现在整屏全刷之前")

# ③ 起点与字段
ob = read("xread/session/open_book.lua")
check('Perf.begin("first_frame")' in ob, "开书入口没有 first_frame 起点")
check("self._open_e2e" in ob, "没有记录端到端上下文")
for k in ("cached_first", "sync_open", "comic", "cloud_ms"):
    check(("self._open_e2e.%s" % k) in ob, "e2e 字段缺 %s" % k)
check("Perf.now_ms()" in ob, "云同步等待没用量化计时器")
for k in ("cached_first=", "sync_on_open=", "comic=", "cloud_ms=", "prefetch_ms="):
    check(k in seg, "first_frame 行缺字段 %s" % k)

# ④ 去重早退收口：必须在 return 之前（按整行比对，注释里的 return 不算）
oc = read("xread/session/open_chapter.lua")
lines = oc.splitlines()
i_key = next(i for i, l in enumerate(lines) if "dedupe chapter key=" in l)
window = lines[i_key:i_key + 10]
joined = "\n".join(window)
check('Perf.finish("open_book", "reason=dedupe")' in joined,
      "去重早退没有收口 open_book（双击会漏配成超长开书）")
check('Perf.finish("first_frame", "reason=dedupe")' in joined,
      "去重早退没有收口 first_frame")
i_fin = next(i for i, l in enumerate(window) if 'Perf.finish("open_book", "reason=dedupe")' in l)
i_ret = next((i for i, l in enumerate(window) if l.strip() == "return"), 999)
check(i_fin < i_ret, "去重收口必须写在 return 之前")

# ⑤ 预取等待进 e2e
pf = read("xread/session/prefetch.lua")
check("self._open_e2e.prefetch_ms" in pf, "预取落盘等待没进 e2e")

print("OK")
PY
then
    log "  上屏钩子 / 首帧收口位置 / e2e 字段 / 去重收口 / 预取等待 全部 PASS"
else
    fail "首帧埋点契约失败"
fi
case_finish