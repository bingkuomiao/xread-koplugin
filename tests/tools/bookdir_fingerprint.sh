#!/bin/bash
# 0.6.302 起重构批次的行为指纹工具。
# 目的：证明「只搬代码、不改行为」——同一本漫画同一批章节，重构前后落盘文件的内容必须一致。
#
# 用法：
#   bash tests/tools/bookdir_fingerprint.sh <目录>                 # 打印清单 + 清单指纹
#   bash tests/tools/bookdir_fingerprint.sh <目录> --out a.tsv     # 落盘清单
#   bash tests/tools/bookdir_fingerprint.sh <目录> --since <epoch> # 只算 mtime >= epoch 的文件
#
# 清单口径：按相对路径排序，每行「sha256  size  relpath」；末尾一行 MANIFEST_SHA256=<清单的 sha256>。
# 内容相同的两次运行必须给出同一个 MANIFEST_SHA256；时间戳、inode、权限都不参与。
set -u

DIR="${1:-}"
[ -n "$DIR" ] && [ -d "$DIR" ] || { echo "用法: $0 <目录> [--out file] [--since epoch]"; exit 2; }
shift

OUT=""
SINCE=""
PREFIX=""
while [ $# -gt 0 ]; do
    case "$1" in
        --out) OUT="${2:-}"; shift 2 ;;
        --since) SINCE="${2:-}"; shift 2 ;;
        --prefix) PREFIX="${2:-}"; shift 2 ;;
        *) echo "未知参数: $1"; exit 2 ;;
    esac
done

TMP=$(mktemp)
cd "$DIR" || exit 2
# 排除非确定性产物：调试日志、阅读记录、预取中的半成品（.part）都不参与比对。
find . -type f ! -name "*.tmp" ! -name "*.log" ! -name "*.part" ! -name "*.part.txt" \
        ! -name "reading_log.lua" -print0 \
  | while IFS= read -r -d '' f; do
        if [ -n "$SINCE" ]; then
            mt=$(stat -c %Y "$f" 2>/dev/null || echo 0)
            [ "$mt" -ge "$SINCE" ] || continue
        fi
        if [ -n "$PREFIX" ]; then
            case "${f#./}" in
                "$PREFIX"*) ;;
                *) continue ;;
            esac
        fi
        printf '%s  %s  %s\n' "$(sha256sum "$f" | cut -d' ' -f1)" "$(stat -c %s "$f")" "${f#./}"
    done | sort -k3 > "$TMP"

if [ -n "$OUT" ]; then
    cp "$TMP" "$OUT"
fi
cat "$TMP"
echo "MANIFEST_SHA256=$(sha256sum "$TMP" | cut -d' ' -f1)"
rm -f "$TMP"
