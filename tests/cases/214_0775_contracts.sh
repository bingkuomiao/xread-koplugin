#!/bin/bash
# TC-214 0.7.75 契约：统一目录下新增屏保壁纸文件夹 + 版本号推进
# ① <data>/xread/ 统一根下新增 wallpaper/ 子目录，供屏保壁纸存放；
#    paths.lua 提供 M.wallpaperDir() 单一出口，宿主启动时 makePath 确保存在。
# ② 版本号推进到 0.7.75。
CASE_ID="214_0775_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-214 0.7.75 屏保壁纸目录与版本号契约"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

paths = read("xread/core/paths.lua")
main = read("main.lua")
meta = read("_meta.lua")

# 1) paths.lua：wallpaperDir 是统一根下的单一出口
assert "function M.wallpaperDir()" in paths, "paths.lua 未定义 M.wallpaperDir()"
wp = paths[paths.index("function M.wallpaperDir()"):]
wp = wp[:wp.index("\nend")] if "\nend" in wp else wp
assert 'M.root() .. "/wallpaper"' in wp, "壁纸目录未挂在统一根 <data>/xread/ 下"
assert "wallpaper_dir" in wp, "壁纸目录未做单例缓存"

# 2) main.lua：启动时确保目录存在（只建不覆盖，沿用 makePath 惯例）
assert "Paths.wallpaperDir()" in main, "main.lua 启动时未引用壁纸目录"
assert "util.makePath(Paths.wallpaperDir())" in main, "main.lua 未 makePath 创建壁纸目录"

# 3) 版本号
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta.lua 不一致"

print("0775_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.75 契约未通过"

case_finish
