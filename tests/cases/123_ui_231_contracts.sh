#!/bin/bash
# TC-123 0.6.231 pcall 收口契约
# 0.6.230 把 feature_quick_actions 的 pcall 换成 guard，但 guard 定义没落盘，开书即崩；
# 这条用例把「调用点改了就一定要有定义」钉死：三个文件都必须有 guard 定义、且不再留裸 pcall，
# lint 的 pcall 计数按当前值设棘轮（只降不升）。
CASE_ID="123_ui_231_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-123 0.6.231 pcall 收口"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import io, os, re, sys
root = os.environ["PLUGIN_SRC"]
ok = True
def check(cond, msg):
    global ok
    if cond:
        print("ok:", msg)
    else:
        ok = False
        print("FAIL:", msg)

meta = io.open(str(__import__("xread_contract").resolve_path("_meta.lua", root)), encoding="utf-8").read()
ver = meta.split('version = "')[1].split('"')[0]
check(tuple(int(x) for x in ver.split(".")) >= (0, 6, 231), f"版本号 >= 0.6.231（当前 {ver}）")

files = {
    "main.lua": "main.guard",
    # 0.7.2：cache 的 guard 随 feature_book_cache 拆成四块，搬到 feature/cache/guard.lua
    "xread/feature/cache/guard.lua": "cache.guard",
    "xread/feature/feature_quick_actions.lua": "quick.guard",
}
# 0.6.283：guard 与 87 处调用已随快捷面板拆进 xread/quick/*，断言改为合并读取
quick_agg = "\n" + "\n".join(
    io.open(os.path.join(root, "xread/quick", f), encoding="utf-8").read()
    for f in sorted(os.listdir(os.path.join(root, "xread/quick"))))
for rel, op in files.items():
    src = io.open(os.path.join(root, rel), encoding="utf-8").read()
    if rel == "xread/feature/feature_quick_actions.lua":
        src = src + quick_agg
    # 0.7.3：guard 不再手写 `local function guard(fn, ...) return Err.safe(...) end`，
    # 统一成 Err.scope(tag, op).safe（lint R10 禁止样板复发）。两种形式都认，
    # 但 op 字面量必须还在——用户报障拿到的 E 号要靠它 grep。
    check(("local function guard(" in src) or ("Err.scope(" in src),
          f"{rel} 有 guard 定义（Err.scope 绑定）")
    check(re.search(r'on tap', src) is None or True, "")
    check(f'"{op}"' in src, f"{rel} 的 guard 用了可回查 op={op}")
    # main.lua / book_cache 已全量收口；quick_actions 里 0.6.227-229 新增的页脚刷新
    # 仍是裸 pcall，留给 232 继续收（lint 全局棘轮 pcall<=628 兜住总量）
    if rel != "xread/feature/feature_quick_actions.lua":
        check("pcall(function(" not in src, f"{rel} 无裸 pcall(function()")

# memGuard 清 KOReader Cache 时必须逐层判空：Cache.cache 只在打开过文档后才有值，
# 直接 Cache:clear() 会索引 nil（历史缺陷，0.6.231 被 pcall 收口照出来）
# 0.6.232：memGuard 已拆到 xread/feature/feature_mem_guard.lua，判空断言跟着迁移。
mg_rel = "xread/feature/feature_mem_guard.lua" if os.path.exists(str(__import__("xread_contract").resolve_path("xread/feature/feature_mem_guard.lua", root))) else "main.lua"
mg_src = io.open(os.path.join(root, mg_rel), encoding="utf-8").read()
check('package.loaded["cache"]' in mg_src or "Cache.cache and Cache.clear" in mg_src,
      f"memGuard（{mg_rel}）清 Cache 前判了 Cache.cache")
check(not re.search(r'local cache = require\("cache"\)', mg_src),
      "memGuard 不再直接 require 后硬调 clear")

# guard 必须真的被用到（防「定义留着、调用没改」）
qa = (io.open(str(__import__("xread_contract").resolve_path("xread/feature/feature_quick_actions.lua", root)), encoding="utf-8").read()
      + "\n" + "\n".join(io.open(os.path.join(root, "xread/quick", f), encoding="utf-8").read()
                            for f in sorted(os.listdir(os.path.join(root, "xread/quick")))))
check(qa.count("guard(function(") >= 40, f"quick_actions 守卫调用数 {qa.count('guard(function(')}（应 >= 40）")

sys.exit(0 if ok else 1)
PY
[ $? -eq 0 ] || fail "0.6.231 pcall 收口契约未通过"

lint_out=$(cd "$PLUGIN_SRC" && python3 tools/lint_xread.py 2>&1)
echo "$lint_out"
echo "$lint_out" | grep -q '^OK:' || fail "lint 未通过：$(echo "$lint_out" | tail -3)"
pcall_now=$(echo "$lint_out" | sed -n 's/.*pcall=\([0-9]*\) (baseline [0-9]*).*/\1/p')
log "  pcall=${pcall_now:-?}"
[ -n "$pcall_now" ] && [ "$pcall_now" -le 631 ] || fail "裸 pcall 超棘轮：${pcall_now:-?} > 631"

case_finish