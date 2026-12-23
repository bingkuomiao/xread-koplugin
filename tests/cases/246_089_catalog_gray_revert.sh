#!/bin/bash
# TC-246 0.8.9：回退目录页右侧 0xF4 浅灰底纹，恢复并加深 Blitbuffer.COLOR_GRAY_D（0xDD）底板
CASE_ID="246_089_catalog_gray_revert"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-246 0.8.9 目录右侧灰底回退"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta.lua")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta.lua 不一致"

cv = read("xread/book/catalog_view.lua")
assert "LIST_GAP_BG" not in cv, "catalog_view.lua 仍残留 0.8.6 的 LIST_GAP_BG 底板变量"
assert "colorFromRGBA(0xF4" not in cv, "catalog_view.lua 仍残留 0xF4 浅灰底板特判"
assert "background = Blitbuffer.COLOR_GRAY_D," in cv, "目录右侧底板未加深到 Blitbuffer.COLOR_GRAY_D"
assert "background = Blitbuffer.COLOR_GRAY_D," in cv.split("local right = FrameContainer:new{", 1)[1][:300], \
    "目录右侧 FrameContainer 底板未加深 COLOR_GRAY_D"

lj = "/opt/koreader/lib/koreader/luajit"
p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path("xread/book/catalog_view.lua", root)],
                   capture_output=True, text=True)
assert p.returncode == 0, "语法错误 catalog_view.lua: %s" % p.stderr
print("089_catalog_gray_revert_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.9 目录灰底回退静态契约未通过"

case_finish