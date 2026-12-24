#!/bin/bash
# TC-303 本地升级包目录收口到 <data>/xread/update/local
CASE_ID="303_0865_local_update_dir"
source "$(dirname "$0")/../lib/common.sh"
case_begin "TC-303 本地升级包目录收口"
python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
from xread_contract import read_text
root = Path(sys.argv[1])
paths = read_text("core/paths", root)
assert 'function M.updateLocalDir() return M.updateDir() .. "/local" end' in paths, "Paths 缺少 updateLocalDir"
main = __import__("xread_contract").resolve_path("main", root).read_text()
assert "util.makePath(Paths.updateLocalDir())" in main, "启动未自动创建 update/local"
pkg = read_text("menus/updater_package", root)
seg = pkg[pkg.index("function Updater:findLocalPackages()"):pkg.index("function Updater:checkLocal()")]
assert "paths_update_local" in seg and "self.plugin_root" not in seg, "findLocalPackages 仍扫描插件根目录或未走 update/local"
upd = read_text("menus/updater", root)
assert "paths_update_local = function() return Paths.updateLocalDir() end" in upd
about = read_text("menus/update_about", root)
assert "xread/update/local" in about and "插件目录本地安装包" not in about, "关于本机提示未切到 update/local"
jobs = read_text("menus/update_jobs", root)
assert "放到 xread/update/local" in jobs and "插件目录（xread.koplugin）" not in jobs, "权限错误提示未切到 update/local"
upd_menu = read_text("menus/update", root)
assert "本地更新目录里已备好新版本" in upd_menu, "本地更新提示文案未切换"
print("local_update_dir_static=PASS")
PY
[ "$?" -eq 0 ] || fail "本地更新目录静态契约未通过"
case_finish
