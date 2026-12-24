#!/bin/bash
# TC-151 0.6.280：封面缓存纳入额度回收、面板度量唯一实现
CASE_ID="151_280_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-151 0.6.280 缓存额度与面板度量收口"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel):
    if rel.endswith("feature_quick_actions.lua"):
        qdir = __import__("xread_contract").resolve_path("xread/quick", root)
        return (__import__("xread_contract").read_text(rel, root) + "\n"
                + "\n".join(p.read_text(encoding="utf-8") for p in sorted(qdir.glob("*.lua"))))
    return __import__("xread_contract").read_text(rel, root)

meta = read("_meta.lua")
ver = meta.split('version = "')[1].split('"')[0]
assert tuple(int(x) for x in ver.split(".")) >= (0, 6, 280), f"版本号低于 0.6.280：{ver}"

# ---------- ① 封面缓存有上限，且按最久未用回收 ----------
cc = read("xread/cache/cover_cache.lua")
assert "function CoverCache:stats(" in cc, "封面缓存没有统计入口"
assert "function CoverCache:trim(max_mb, protect_prefix)" in cc, "封面缓存没有回收入口"
assert "table.sort(entries, function(a, b) return a.mtime < b.mtime end)" in cc, \
    "回收顺序不是最久未用优先"
assert "if total - freed <= limit then break end" in cc, "回收没有在压到上限后停下"
assert "pathFor" in cc and 'head:sub(1, 4) == "\\137PNG"' in cc, \
    "删封面后缺少「坏图/缺图自动重下」的校验前提"

# ---------- ② 两个回收时机都带上了封面 ----------
mg = read("xread/feature/feature_mem_guard.lua")
assert "cov:trim(32)" in mg, "内存守卫没有回收封面缓存"
assert 'Plog.dlog("cover_trim"' in mg, "封面回收没有留日志"
qa = read("xread/feature/feature_quick_actions.lua")
assert "cov:trim(32)" in qa, "关书/手动清理路径没有回收封面缓存"

# ---------- ③ 面板度量只有一份 ----------
assert __import__("xread_contract").resolve_path("xread/panels/panel_metrics.lua", root).exists(), "缺少 panel_metrics"
pm = read("xread/panels/panel_metrics.lua")
assert "function M.new(opts)" in pm, "panel_metrics 没有构造入口"
assert "math.floor(sh * 0.05)" in pm, "行高公式没有收口"
upd = read("xread/menus/update.lua")
bootm = read("xread/menus/boot_manage.lua")
ip = read("xread/panels/info_panel.lua")
assert 'PanelMetrics = require("xread.panels.panel_metrics")' in upd or 'require("xread.panels.panel_metrics")' in upd, "update 没引 panel_metrics"
assert "PanelMetrics.new{" not in upd, "update 又自建面板度量（应下沉到 boot_manage/info_panel）"
assert "PanelMetrics.new{ W = W, sh = sh }" in bootm, "加载管理的度量没有下沉到 boot_manage"
assert "PanelMetrics.new{ W = W, sh = sh }" in ip, "关于本机的度量没有下沉到 info_panel"
assert "local row_h = math.max(Screen:scaleBySize(44)" not in ip, "行高公式又被抄进 info_panel"
assert "local row_h = math.max(Screen:scaleBySize(44)" not in bootm, "行高公式仍在面板里各写一份"
assert bootm.count('local VerticalGroup = require("ui/widget/verticalgroup")') == 1, \
    "widget require 仍在函数体里重复"

print("contracts_280=1")
PY
[ "$?" -eq 0 ] || fail "0.6.280 静态契约未通过"

EMU_TIMEOUT=340 emu_start "home" "cover_trim_unit"
emu_wait_mark "mode=home done" 180
emu_wait_mark "flow=cover_trim_unit done" 150
emu_settle 3
assert_no_fatal
line=$(grep -m1 'flow=cover_trim_unit done' "$EMU_LOG" 2>/dev/null)
[ -n "$line" ] || fail "没有 cover_trim_unit 标记"
log "  $line"
echo "$line" | grep -q 'verdict=PASS' || fail "封面回收自判不是 PASS"
echo "$line" | grep -q 'rm=2' || fail "回收张数不对（可能没按最久未用）"
echo "$line" | grep -q 'protect=true' || fail "受保护的封面被删了"

case_finish
