#!/bin/bash
# TC-101 cover_pipeline 不得再引用未定义全局（0.6.222 现场：GridShelf nil）
CASE_ID="101_cover_pipeline_globals"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-101 封面管线全局依赖"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])
p = __import__("xread_contract").resolve_path("xread/cache/cover_pipeline.lua", root)
s = p.read_text(encoding="utf-8")
assert "xread.shelf_grid" not in s, "封面管线仍引用已删除的 shelf_grid"
assert 'local BookFilter = require("xread.data.book_filter")' in s, "封面管线缺 BookFilter require"
print("cover_pipeline_requires=1")
PY
[ "$?" -eq 0 ] || fail "封面管线 require 不完整"

out=$(/opt/koreader/lib/koreader/luajit -e "local fn,e=loadfile([[$PLUGIN_SRC/xread/cache/cover_pipeline.lua]]); print(fn and 'OK' or e)" 2>&1)
[ "$out" = "OK" ] || fail "cover_pipeline.lua: $out"

case_finish
