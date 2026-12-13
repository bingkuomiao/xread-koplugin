#!/bin/bash
# xread.koplugin lint 包装（v0.6.204）。KOReader 交付包不带 python，本地/CI 用系统 python3。
set -u
DIR="$(cd "$(dirname "$0")" && pwd)"
exec python3 "$DIR/lint_xread.py" "$@"
