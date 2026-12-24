#!/bin/bash
# 一次产出「发布版 + 测试版」两个包（0.6.291 起的统一出包入口）
#
#   发布版：xread.koplugin_v<版本>_<stamp>.tar.gz  → 进 filelist.json，插件自动更新会装它
#   测试版：xread.koplugin_v<版本>_<stamp>.zip     → 不进 filelist，手动下载放 xread/update/local/，
#            「更多 → 关于本机 → 检查更新」按本地包安装，不会推给所有设备
#
# 同一份源码 + 同一个 --stamp 可复现：脚本内先连打两次比对 md5，再取其中一份作为产物。
#
# 用法（在 xread.koplugin 目录内）：
#   bash tools/release.sh                 # 输出到 ../release/<版本>/v1
#   bash tools/release.sh --out /tmp/out --stamp 20261213-1511
set -euo pipefail

PLUGIN_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION=$(sed -n 's/.*version *= *"\([0-9.]*\)".*/\1/p' "$PLUGIN_DIR/_meta.lua" | head -1)
STAMP=$(date +%Y%m%d-%H%M)
OUT=""

while [ $# -gt 0 ]; do
    case "$1" in
        --out)   OUT="$2"; shift 2 ;;
        --stamp) STAMP="$2"; shift 2 ;;
        *) echo "未知参数: $1"; exit 2 ;;
    esac
done
[ -z "$VERSION" ] && { echo "读不到 _meta.lua 版本号"; exit 2; }
[ -z "$OUT" ] && OUT="$PLUGIN_DIR/../release/$VERSION/v1"
mkdir -p "$OUT"

echo "== 构建 v$VERSION @ $STAMP → $OUT"
# --verify 内部连打 v1/v2 并比对 md5，输出 REPRODUCIBLE/NOT REPRODUCIBLE
python3 "$PLUGIN_DIR/tools/build_release.py" --out "$OUT/.verify" --stamp "$STAMP" --verify

BASE="xread.koplugin_v${VERSION}_${STAMP}"
cp -f "$OUT/.verify/v1/$BASE.tar.gz" "$OUT/.verify/v1/$BASE.zip" "$OUT/"
rm -rf "$OUT/.verify"

TAR="$OUT/$BASE.tar.gz"
ZIP="$OUT/$BASE.zip"
[ -f "$TAR" ] && [ -f "$ZIP" ] || { echo "构建产物缺失"; exit 1; }

# --- sidecar：插件按 <包名>.md5 拉取做强校验 ---
md5sum "$TAR" | cut -d' ' -f1 > "$TAR.md5"
md5sum "$ZIP" | cut -d' ' -f1 > "$ZIP.md5"

# --- filelist.json：只登记发布版 tar.gz，测试版 zip 不进自动更新索引 ---
python3 - "$TAR" "$BASE" "$OUT/filelist.json" <<'PY'
import hashlib, json, os, sys, time
tar, base, dest = sys.argv[1], sys.argv[2], sys.argv[3]
data = open(tar, "rb").read()
entry = [{
    "name": base + ".tar.gz",
    "path": "/plugin/" + base + ".tar.gz",
    "size": len(data),
    "lastModified": int(time.time() * 1000),
    "md5": hashlib.md5(data).hexdigest(),
    "isDirectory": False,
}]
open(dest, "w", encoding="utf-8").write(json.dumps(entry, ensure_ascii=False, indent=4))
print("filelist:", dest)
PY

echo
echo "== 产物"
ls -l "$TAR" "$ZIP" "$TAR.md5" "$ZIP.md5" "$OUT/filelist.json"
echo
echo "== 上传清单（NAS plugin/ 目录）"
echo "  发布版：$BASE.tar.gz + .md5  并覆盖 filelist.json（插件自动更新读它）"
echo "  测试版：$BASE.zip + .md5     （只放包，不改 filelist）"
echo
echo "== 测试版手动安装"
echo "  下载 $BASE.zip → 放进 xread/update/local/ → 更多 → 关于本机 → 检查更新 → 安装本地包"
