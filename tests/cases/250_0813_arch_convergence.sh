#!/bin/bash
# TC-250 0.8.21：架构收敛第九批（uikit 基础层收口 / 死模块清理 / 计时模块合并 / 插件管理行高适配）
CASE_ID="250_0813_arch_convergence"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-250 0.8.21 架构收敛第九批"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path

root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

META = read("_meta")
assert __import__("os").environ["XREAD_VERSION_LINE"] in META, "版本号与 _meta.lua 不一致"

moved = ("layout", "ui_common", "overlay", "dialog_card", "card_autotest")
for name in moved:
    assert (root / "xread/uikit" / (name + ".lua")).is_file(), "uikit 缺少迁移模块: " + name
    assert not (root / "xread/panels" / (name + ".lua")).exists(), "panels 仍残留旧路径: " + name
# 0.8.56：card_text 单消费者叶子已内联进 dialog_card，不再保留独立模块
assert not __import__("xread_contract").resolve_path("xread/uikit/card_text.lua", root).exists(), "card_text 已内联删除"
assert "local CardText = {}" in read("uikit/dialog_card") and "CardText.wrapText" in read("uikit/dialog_card"), "dialog_card 未承接 card_text"

old_strings = ["xread.panels." + n for n in list(moved) + ["card_text"]] + ["xread/panels/" + n + ".lua" for n in list(moved) + ["card_text"]]
for p in list(root.glob("xread/**/*.lua")) + [__import__("xread_contract").resolve_path("main", root)]:
    text = p.read_text(encoding="utf-8", errors="ignore")
    for needle in old_strings:
        assert needle not in text, f"{p.relative_to(root)} 仍引用旧模块 {needle}"

for p in root.glob("xread/uikit/**/*.lua"):
    text = p.read_text(encoding="utf-8", errors="ignore")
    assert 'xread.panels.' not in text and 'xread/panels/' not in text, f"uikit 仍反向依赖 panels: {p.relative_to(root)}"

assert not __import__("xread_contract").resolve_path("xread/menus/json.lua", root).exists(), "死模块 menus/json.lua 未删除"
assert not __import__("xread_contract").resolve_path("xread/core/wall_clock.lua", root).exists(), "已合并的 core/wall_clock.lua 未删除"
for p in list(root.glob("xread/**/*.lua")) + [__import__("xread_contract").resolve_path("main", root), root / "dev/autotest_home_flow.lua"]:
    text = p.read_text(encoding="utf-8", errors="ignore")
    assert "xread.core.wall_clock" not in text, f"{p.relative_to(root)} 仍引用 wall_clock"

timer = read("core/timer")
assert "function M.now()" in timer and "ffiutil.gettime()" in timer, "core/timer 未承接墙钟 now()"

up = read("menus/update")
bm = read("menus/boot_manage")
assert 'row_h = math.min(row_h, Screen:scaleBySize(34))' in bm, "插件管理行高未回收到 34（一屏放不下）"
assert 'SettingRows.segButton(Font:getFace("cfont", 17))' in bm or 'SettingRows.segButton(Font:getFace("cfont", 17))' in up, "同步按钮字号未保持 17"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in tuple("xread/uikit/%s.lua" % n for n in moved) + (
        "xread/core/timer.lua", "xread/menus/update.lua", "main.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)

print("arch_0813=1 moved=6 dead_removed=2 timer_now=1")
PY
[ "$?" -eq 0 ] || fail "0.8.21 架构收敛契约未通过"

case_finish