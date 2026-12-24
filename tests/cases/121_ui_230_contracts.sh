#!/bin/bash
# TC-121 0.6.230 表单/设置行收口契约
# 断言：
#   1) 版本 >= 0.6.230；
#   2) 共享骨架存在：xread/panels/form_panel.lua（show/editField/metrics）、xread/panels/setting_rows.lua（segButton/group/stepper）；
#   3) 骨架已落地：account/server 不再各自声明 FieldRow / InputDialog；cache/test 不再各自声明 SegButton 类；
#   4) 8 行重复窗口（进包代码）：total <= 75，account<->server == 0；
#   5) lint：pcall <= 680、setDirty <= 40、raw_full == 0。
CASE_ID="121_ui_230_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-121 0.6.230 表单与设置行收口"

cd "$KOREADER_DIR" || { fail "无法进入 $KOREADER_DIR"; case_finish; exit 0; }

python3 - "$PLUGIN_SRC" <<'PY'
import hashlib, io, itertools, re, sys
from collections import Counter, defaultdict
from pathlib import Path

root = Path(sys.argv[1])
ok = True
def check(cond, msg):
    global ok
    if not cond:
        ok = False
        print("FAIL:", msg)
    else:
        print("ok:", msg)

meta = io.open(__import__("xread_contract").resolve_path("_meta", root), encoding="utf-8").read()
m = re.search(r'version\s*=\s*"([\d.]+)"', meta)
ver = tuple(int(x) for x in m.group(1).split(".")) if m else (0,)
check(ver >= (0, 6, 230), f"版本号 >= 0.6.230（当前 {m.group(1) if m else '?'}）")

fp = __import__("xread_contract").resolve_path("panels/form_panel", root)
sr = __import__("xread_contract").resolve_path("panels/setting_rows", root)
check(fp.exists(), "xread/panels/form_panel.lua 存在")
check(sr.exists(), "xread/panels/setting_rows.lua 存在")
fps = io.open(fp, encoding="utf-8").read() if fp.exists() else ""
srs = io.open(sr, encoding="utf-8").read() if sr.exists() else ""
for name in ("function M.metrics", "function M.editField", "function M.show"):
    check(name in fps, f"form_panel 提供 {name.split()[-1]}")
for name in ("function M.segButton", "function M.group", "function M.stepper"):
    check(name in srs, f"setting_rows 提供 {name.split()[-1]}")

acc = io.open(__import__("xread_contract").resolve_path("menus/account", root), encoding="utf-8").read()
srv = io.open(__import__("xread_contract").resolve_path("menus/server", root), encoding="utf-8").read()
check("FieldRow" not in acc, "account.lua 不再自带字段行")
check("InputDialog" not in acc, "account.lua 不再自带输入弹窗")
check("FieldRow" not in srv, "server.lua 不再自带字段行")
check("FormPanel.show" in acc and "FormPanel.show" in srv, "account/server 都走 FormPanel.show")

cache = io.open(__import__("xread_contract").resolve_path("menus/cache", root), encoding="utf-8").read()
test = io.open(__import__("xread_contract").resolve_path("menus/test", root), encoding="utf-8").read()
for rel, src in (("cache.lua", cache), ("test.lua", test)):
    check("SegButton = InputContainer:extend" not in src, f"{rel} 不再自带分段按钮类")
    check("SettingRows.segButton" in src, f"{rel} 使用共享分段按钮")

# 8 行重复窗口（只算进包代码：xread/** + main.lua）
files = sorted([p for p in (root / "xread").rglob("*.lua")] + [__import__("xread_contract").resolve_path("main", root)])
def windows(text):
    ls = [re.sub(r"\s+", " ", l).strip() for l in text.splitlines()]
    ls = [l for l in ls if l and not l.startswith("--")]
    for i in range(len(ls) - 7):
        w = ls[i:i + 8]
        if sum(len(x) for x in w) < 80:
            continue
        yield hashlib.sha1("\n".join(w).encode()).hexdigest()

owner = defaultdict(set)
for p in files:
    rel = str(p.relative_to(root))
    for h in windows(io.open(p, encoding="utf-8", errors="replace").read()):
        owner[h].add(rel)
pairs = Counter()
for h, rels in owner.items():
    if len(rels) < 2:
        continue
    for a, b in itertools.combinations(sorted(rels), 2):
        pairs[(a, b)] += 1
total = sum(pairs.values())
acc_srv = pairs.get(("xread/menus/account.lua", "xread/menus/server.lua"), 0)
print(f"dup_windows_total={total} account_server={acc_srv}")
check(total <= 75, f"重复窗口 <= 75（当前 {total}）")
check(acc_srv == 0, f"account<->server 重复窗口 == 0（当前 {acc_srv}）")

sys.exit(0 if ok else 1)
PY
[ $? -eq 0 ] || fail "0.6.230 表单/设置行收口契约未通过"

# lint：pcall / setDirty / raw_full
lint_out=$(cd "$PLUGIN_SRC" && python3 tools/lint_xread.py 2>&1)
echo "$lint_out"
echo "$lint_out" | grep -q '^OK:' || fail "lint 未通过：$(echo "$lint_out" | tail -3)"
echo "$lint_out" | grep -qE 'pcall=[0-9]+ \(baseline [0-9]+\)' || fail "lint 未输出 pcall 计数"
pcall_now=$(echo "$lint_out" | sed -n 's/.*pcall=\([0-9]*\) (baseline [0-9]*).*/\1/p')
[ -n "$pcall_now" ] && [ "$pcall_now" -le 680 ] || fail "裸 pcall 超基线：$pcall_now"

case_finish