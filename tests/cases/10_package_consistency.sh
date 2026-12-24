#!/bin/bash
# TC-10 交付包一致性（不依赖模拟器，秒级）
# 规则（0.6.201 起）：
#   1. 运行时 tar.gz 只能有 xread.koplugin/ —— 绝不能带 tests/（热更新按文件碰撞替换，
#      带进去就落到设备上，占空间、污染 changed 统计、还带测试造包代码）。
#   2. 交付 zip 允许带 tests/，但只校验 xread.koplugin/ 子树与源码、部署一致。
#   3. zip 必须与 tar.gz 完全同名（只差扩展名）：xread.koplugin_v<ver>_<stamp>.{tar.gz,zip}
CASE_ID="10_package_consistency"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-10 交付包一致性"

PKG_DIR="$PKG_DIR" PLUGIN_SRC="$PLUGIN_SRC" DEPLOY="$DEPLOY" python3 - <<'PY'
import zipfile, tarfile, hashlib, os, sys, glob
pkg = os.environ["PKG_DIR"]
deploy = os.environ["DEPLOY"]
src = os.environ["PLUGIN_SRC"]

def md5_bytes(b): return hashlib.md5(b).hexdigest()
def md5_file(p): return md5_bytes(open(p, "rb").read())

# --- 运行时 tar：必须存在，且只能有插件子树 ---
tars = sorted(glob.glob(os.path.join(pkg, "xread.koplugin_v*.tar.gz")), key=os.path.getmtime)
if not tars:
    print("FAIL: 没有运行时 tar.gz"); sys.exit(1)
tpath = tars[-1]
base = tpath[:-len(".tar.gz")]          # 与 zip 同名的基名
print("runtime tar: " + os.path.basename(tpath))
t = tarfile.open(tpath, "r:gz")
names = [n for n in t.getnames() if not n.endswith("/")]
bad_tar = [n for n in names if not n.startswith("xread.koplugin/") and n != "xread.koplugin"]
if bad_tar:
    print("FAIL: 运行时包混入非插件文件: " + ", ".join(bad_tar[:10]))
    sys.exit(1)
print(f"  runtime files={len(names)} (tests/ 已排除)")

# --- 交付 zip：必须与 tar 同名，只差扩展名 ---
zpath = base + ".zip"
if not os.path.exists(zpath):
    print("FAIL: 缺少与 tar 同名的交付 zip: " + os.path.basename(zpath))
    print("  同名规则：xread.koplugin_v<ver>_<stamp>.tar.gz / .zip")
    sys.exit(1)
z = zipfile.ZipFile(zpath)
import xread_contract as _C
main_name = "xread.koplugin/" + _C.resolve_rel("main")
if main_name not in z.namelist():
    print("FAIL: 交付 zip 顶层没有 " + main_name)
    sys.exit(1)
print("delivery zip: " + os.path.basename(zpath))

bad = []
checked = 0
extras = []
for name in z.namelist():
    if name.endswith("/"):
        continue
    if not name.startswith("xread.koplugin/"):
        extras.append(name)   # tests/ 等允许存在，不参与运行时一致性
        continue
    rel = name.split("/", 1)[1]
    checked += 1
    data = md5_bytes(z.read(name))
    for base, label in ((src, "src"), (deploy, "deploy")):
        p = os.path.join(base, rel)
        if not os.path.exists(p):
            bad.append(f"{label} missing: {rel}")
        elif md5_file(p) != data:
            bad.append(f"{label} diff: {rel}")
print(f"  runtime checked={checked} extras={len(extras)} mismatches={len(bad)}")
if extras:
    print("  extras: " + ", ".join(sorted(set(e.split('/')[0] for e in extras))[:5]))
for line in bad[:10]:
    print("  " + line)
sys.exit(1 if bad else 0)
PY
rc=$?
[ "$rc" -ne 0 ] && fail "运行时 tar / 交付 zip 与源码、部署不一致"

case_finish
