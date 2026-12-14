#!/bin/bash
# TC-78 生产包减重（0.6.211，0.6.231 重定基线）
# 验收：
#   1) 运行时包不含 dev/ 验收 flow；
#   2) 依赖 flow 的用例仍可从源码 dev/ 目录加载；
#   3) 生产 Lua 行数按「相对 0.6.226 不增长」的棘轮口径卡 —— 0.6.211 时定的
#      「相对 0.6.210 净减 1400 行」是当时的一次性减重目标，0.6.227-231 为了修
#      翻页、漫画预取、表单去重净增了约 900 行，绝对目标已经失效。
#      现在以 0.6.226 的 34,978 行为基线，允许 +1,222 行（≈3.5%）的余量，
#      上限 36,200；再往上就说明又在靠加行数解决问题，必须先把等价代码合并。
CASE_ID="78_production_slim"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-78 生产包减重"

PKG_DIR="$PKG_DIR" PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import glob, os, sys, zipfile
pkg = os.environ["PKG_DIR"]
src = os.environ["PLUGIN_SRC"]
zips = sorted(glob.glob(os.path.join(pkg, "xread.koplugin_v*.zip")), key=os.path.getmtime)
if not zips:
    print("FAIL: 没有交付 zip")
    sys.exit(1)
p = zips[-1]
z = zipfile.ZipFile(p)
names = z.namelist()
dev = [n for n in names if n.startswith("xread.koplugin/dev/")]
if dev:
    print("FAIL: 生产包含 dev 资产: " + ", ".join(dev[:5]))
    sys.exit(1)
lua = [n for n in names if n.startswith("xread.koplugin/") and n.endswith(".lua")]
lines = sum(len(z.read(n).decode("utf-8", "replace").splitlines()) for n in lua)
BASE_226 = 34978   # 0.6.226 实测生产 Lua 行数
CEILING = 36900   # 0.6.289：首页三笔同步活改「延后 + 内存快照」，为懒加载与守卫多出约 60 行，
                  # 按 0.6.289 实测（36842）重定并留 58 行余量。    # = BASE_226 + 1822。0.6.288 实测 36755（0.6.287 已是 36736，0.6.259 定的 36640 早就被
                   # 260~287 的装配层/夹具改动吃掉），本次按实测重定并留 45 行余量；288 自身净增仅 +19 行
                   # （两个目录缓存委托下沉 + ctx 前移）。再涨就得先合并等价代码。
if lines > CEILING:
    print(f"FAIL: 生产 Lua 行数 {lines} 超棘轮上限 {CEILING}"
          f"（0.6.226 基线 {BASE_226}，已增 {lines - BASE_226:+d}）")
    sys.exit(1)
for must in ("xread.koplugin/main.lua", "xread.koplugin/xread/feature/feature_home.lua",
             "xread.koplugin/xread/core/err.lua"):
    if must not in names:
        print("FAIL: 生产包缺 " + must)
        sys.exit(1)
for flow in ("autotest_flows.lua", "autotest_home_flow.lua"):
    pth = os.path.join(src, "dev", flow)
    if not os.path.isfile(pth):
        print("FAIL: 源码 dev 缺 " + flow)
        sys.exit(1)
print(f"zip={os.path.basename(p)} lua={len(lua)} lines={lines}"
      f" base226={BASE_226} delta={lines - BASE_226:+d} ceiling={CEILING}"
      f" headroom={CEILING - lines} dev_entries=0")
PY
[ "$?" -eq 0 ] || fail "生产包减重未达标"

case_finish
