#!/bin/bash
# TC-382 0.8.161 审查建议修复第九轮：异步 HTTP 生命周期清理、更新/壁纸同步状态回收、原始封面缓存原子写、util 回滚保护、漫画预取统计原子写
CASE_ID="382_08161_review_fixes_round9"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-382 审查建议修复第九轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(key): return C.read_text(key, plugin)

# 1) 异步 HTTP：scope 回调通过 Lifecycle.add_cleanup 注册，退出时能正确摘除
ah = read("net/async_http")
assert 'entry = LC.add_cleanup(scope, function() Async.cancel(req) end)' in ah
assert 'scope._cleanups[#scope._cleanups + 1] = entry' in ah

# 2) 壁纸同步：task scope 被外部关闭/休眠时复位 _wallpaper_syncing 并关闭提示/遮罩；无 task scope 直接失败
wp = read("menus/update_wallpaper")
assert 'if LC and not task_scope then' in wp
assert 'self._wallpaper_syncing = false' in wp
assert 'LC.add_cleanup(task_scope, function()' in wp
assert 'if self._wallpaper_syncing then\n                            self._wallpaper_syncing = false' in wp
assert 'guard(function() ProgressToast.close() end)' in wp
assert 'guard(function() Trapper:clear() end)' in wp

# 3) 更新安装：绑定 scope cleanup，scope 关闭时复位 _update_installing 与进度提示
up = read("menus/update")
assert 'local scope = Timer.app_scope()' in up
assert 'cleanup_entry = LC.add_cleanup(scope, function()' in up
assert 'if self._update_installing then\n                    self._update_installing = false' in up
assert 'detach_cleanup()\n            self._update_installing = false' in up
assert 'end, 600, SHARED, scope)' in up

# 4) 首页原始封面缓存：.bb8 写临时文件并校验 write/close 后再 rename
up2 = read("uikit/ui_primitives")
assert 'local rp = cover_raw_path(path, width, height)' in up2
assert 'local tmp = rp .. ".tmp"' in up2
assert 'local okw = f:write(ffi.string(bb.data, width * height))' in up2
assert 'local okc = f:close()' in up2
assert 'if okw and okc and os.rename(tmp, rp) then return end' in up2
assert 'Safe.probe(os.remove, tmp)' in up2

# 5) util 原子写/拷贝 close 校验；move_file_safe 安装后校验失败时恢复源文件
ut = read("uikit/util")
assert 'local closed,close_error=f:close()' in ut
assert 'if not ok or flushed==nil or not closed then' in ut
assert 'local closed,close_error=output:close()' in ut
assert 'if ok and not closed then ok=false; err=close_error end' in ut
assert 'local restored_source=os.rename(target,source)' in ut
assert 'local copied_source=U.copy_file_stream(target,source)' in ut
assert 'os.remove(target)\n                os.rename(old_backup,target)' in ut

# 6) 漫画预取统计：.part.txt 临时写校验后 rename，超时/清理一并删除 .tmp
cp = read("feature/cache/comic_open_prefetch")
assert 'local part_txt = path .. ".part.txt"' in cp
assert 'local f = io.open(part_txt .. ".tmp", "w")' in cp
assert 'if not (okw and okc and os.rename(part_txt .. ".tmp", part_txt)) then' in cp
assert 'guard(os.remove, part .. ".txt.tmp")' in cp
assert 'guard(os.remove, tmp0 .. ".txt.tmp")' in cp
assert 'guard(os.remove, path .. ".part.txt.tmp")' in cp

print("review_fixes_round9=PASS")
PY
[ "$?" -eq 0 ] || fail "第九轮审查建议修复静态契约未通过"

echo "PASS: TC-382 static contracts"
