#!/bin/bash
# TC-131 JSON 出口契约（0.6.259）
# 背景：内置 LuaJSON 在缺 lpeg 时 require("json") 成功但没有 decode，
#      只看 require 是否抛错会拿到空壳，解码全部静默失败（书架/目录/更新全空）。
# 验收：1) 全仓只有 core/json.lua 允许直接 require("json")
#      2) 出口必须以「有 decode 才算可用」判定，并回退 dkjson
#      3) 四个使用点都走 xread.core.json
CASE_ID="131_json_outlet_contract"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-131 JSON 出口契约"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

outlet = __import__("xread_contract").resolve_path("core/json", root)
assert outlet.exists(), "缺少 core/json"
src = outlet.read_text(encoding="utf-8")
assert 'type(m.decode) == "function"' in src, "出口没有「有 decode 才算可用」判定"
assert "dkjson" in src, "出口没有 dkjson 回退"
assert "function M.decode" in src and "function M.encode" in src, "出口缺少 decode/encode"

# 全仓除出口外不得直接 require("json")
bad = []
for f in root.rglob("*.lua"):
    rel = __import__("xread_contract").normalize_key(f.relative_to(root).as_posix())
    if rel == "core/json":
        continue
    txt = f.read_text(encoding="utf-8", errors="ignore")
    if 'require("json")' in txt or "require('json')" in txt:
        bad.append(rel)
assert not bad, "以下文件绕过统一出口直接 require(\"json\")：" + ", ".join(sorted(bad))

for rel in ["net/client", "menus/updater",
            "data/json_cache", "menus/update"]:
    txt = __import__("xread_contract").resolve_path(rel, root).read_text(encoding="utf-8")
    assert 'require("xread.core.json")' in txt, rel + " 未走统一 JSON 出口"

print("json_outlet=1")
PY
[ "$?" -eq 0 ] || fail "JSON 出口契约未通过"

out=$(/opt/koreader/lib/koreader/luajit -e "local fn,e=loadfile([[$(xread_src core/json)]]); print(fn and 'OK' or e)" 2>&1)
[ "$out" = "OK" ] || fail "core/json.lua: $out"

case_finish
