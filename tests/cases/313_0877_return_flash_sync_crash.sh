#!/bin/bash
# TC-313 0.8.77：夜间正文直返首页白闪 + 书架返回首页约 1s 后二次闪动 + 维护同步崩溃
CASE_ID="313_0877_return_flash_sync_crash"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-313 0.8.77 返回首页闪屏与维护同步崩溃修复契约"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, re, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return C.read_text(rel, plugin)

# 1) 维护管理：后端壁纸同步回调不得再引用未定义全局 SHARED
tm = read("menus/test")
assert "local Shared = env.SHARED" in tm, "menus/test 未捕获 Shared"
assert not re.search(r"(?<![.\w])SHARED\b", tm), "menus/test 仍有未定义全局 SHARED"
assert "Shared.services.lifecycle.next_tick(function() Shared.services.menu_entries.syncWallpapers(self) end, Shared.services.lifecycle.app())" in tm, "维护同步回调未改为 Shared"

# 2) 工具栏首页直返：夜间稳态不得再强制 full；resume_mode 只取 home_transition_mode
tb = read("uikit/reader_toolbar")
assert "night_check" not in tb and "resume_mode = Repaint.full_mode()" not in tb, "工具栏首页直返仍会夜间强制 full"
assert 'local resume_mode = (direct == true and label == "首页")' in tb
assert "and Repaint.home_transition_mode() or nil" in tb

# 3) 书架返回首页：不得再 1.2s 后按签名整页重建
su = read("host/shelf_ui")
assert "shelf.return_home" not in su, "shelf_ui 仍保留返回首页延迟重建定时器"
seg = su[su.find("local function returnToHome()"):su.find("local view\n")]
assert "refreshHomeIfOpen" not in seg, "returnToHome 仍会延迟重建首页"
assert "Timer.after" not in seg, "returnToHome 仍含延时回调"

# 4) 首页直返复用活着的首页：onClose(false)，不重建、不 commit full
cl = read("quick/close")
home = cl[cl.index("api.closeBookToHome = function(self, direct)"):]
assert "local reuse_home = direct == true and home_before_shown and true or false" in home, "首页直返缺少存活首页复用判定"
assert "ui:onClose(false)" in home, "首页直返关闭阅读器仍强制 full（夜间会白闪）"
assert "view:raise_window(reuse_home == true)" in home, "复用首页抬窗参数未传"
assert "[XRead][HomePaint] mode=" in home and "reuse=true" in home, "复用首页缺少 HomePaint 日志"
assert "if direct and not reuse_home then" in home, "复用首页仍会 Repaint.commit 全刷"
assert home.index('_clearDocSwitching("home")') < home.index("api._commitReadProgress(self)"), "清零未早于进度提交"

lj = "/opt/koreader/lib/koreader/luajit"
for key in ("menus/test", "uikit/reader_toolbar", "host/shelf_ui", "quick/close"):
    path = C.resolve_path(key, plugin)
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % path],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (key, p.stderr)
print("0877_return_flash_sync_crash_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.77 返回首页闪屏/维护同步崩溃静态契约未通过"

case_finish
