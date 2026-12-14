#!/bin/bash
# TC-78 生产包减重（0.6.211，0.6.231 重定基线）
# 验收：
#   1) 运行时包不含 dev/ 验收 flow；
#   2) 依赖 flow 的用例仍可从源码 dev/ 目录加载；
#   3) 生产 Lua 行数按棘轮口径卡：以 0.6.226 的 34,978 行为基线，每次成批新增
#      功能后按最新实测值重定上限并留约 76 行余量，同时在常量处写明本次增量
#      来源，绝不裸放宽阈值。当前上限 37,420（0.7.12 实测 37,344）。
#      0.6.211 时定的「相对 0.6.210 净减 1400 行」是一次性减重目标，
#      0.6.227-231 修翻页/漫画预取/表单去重净增约 900 行后已失效。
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
CEILING = 37420   # 0.7.12：0.7.8~0.7.12 漫画缓存窗口/淘汰重构 + 方案B 多书保护
                  # + 首页守卫 + 往前预取对齐后，按 0.7.12 实测（37344）重定并留 76 行余量。
                  # 较 0.7.7（37074）净增 270 行，git diff --numstat 逐文件核对：
                  #   comic_open +173（跳章裁剪/全局保护纯函数外提守 R7、trim 计算、往前 1 话）
                  #   comic_cache +21（容量总量口径）、新增 core/comic_read_index +62
                  #   feature_home +10（阅读态守卫）、session/prefetch +1、close +3。
                  # 全部是新增功能与必要注释，不是等价代码重复，也未新增环。
                  # 历史：0.7.7 实测 37074→37150；0.6.288 36755→36800；0.6.289 36842→36900。
                  # 再涨就得先合并等价代码。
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
