#!/bin/bash
# TC-46 菜单重复守卫（0.6.209）
# 断言：feature_book_settings <=350 行；它与 feature_menus 的 8 行同口径重复窗口为 0。
CASE_ID="46_menu_dup_guard"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-46 菜单重复守卫"
cd "$KOREADER_DIR" || { fail "无法进入 $KOREADER_DIR"; case_finish; exit 0; }

python3 - "$PLUGIN_SRC" <<'PY'
import re, hashlib, sys
from pathlib import Path
root = Path(sys.argv[1])
a = __import__("xread_contract").resolve_path("feature/feature_book_settings", root)
b = __import__("xread_contract").resolve_path("feature/feature_menus", root)
def norm(l):
    l = l.strip()
    l = re.sub(r"\s+", "", l)
    l = re.sub(r"--.*$", "", l)
    return l
A = [norm(x) for x in a.read_text(errors="replace").splitlines()]
B = [norm(x) for x in b.read_text(errors="replace").splitlines()]
print(f"feature_book_settings lines={len(A)}")
assert len(A) <= 350, "feature_book_settings >350"
wa = {hashlib.sha1("\n".join(A[i:i+8]).encode()).hexdigest() for i in range(len(A)-7)}
windows = 0
for j in range(len(B)-7):
    if hashlib.sha1("\n".join(B[j:j+8]).encode()).hexdigest() in wa:
        windows += 1
print(f"duplicate_8line_windows={windows}")
assert windows == 0, f"仍有 {windows} 个 8 行重复窗口"
PY
[ $? -eq 0 ] || fail "菜单行数或重复窗口不达标"

case_finish
