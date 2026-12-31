#!/bin/bash
# TC-378 0.8.158 审查建议修复第六轮：子进程产物原子写、超时回收与清理、任务清理顺序
CASE_ID="378_08158_review_fixes_round6"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-378 0.8.158 审查建议修复第六轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(key): return C.read_text(key, plugin)

# 1) 漫画预取：取消最终阻塞回收、轮询总超时、改名不先删旧包
cp = read("feature/cache/comic_open_prefetch")
assert "guard(ffiutil.isSubProcessDone, pid, false)" in cp
assert "guard(ffiutil.isSubProcessDone, pid, true)" in cp
assert "os.time() - started >= 180" in cp, "漫画预取轮询缺少总超时"
assert 'Plog.dlogw("comic_prefetch", "timeout i=%d wait=%ds"' in cp
assert 'guard(os.remove, path .. ".part.txt")' in cp or 'guard(os.remove, tmp0 .. ".txt")' in cp
assert 'job.pid, job.part = pid, path .. ".part"' in cp
assert 'if lfs.attributes(path, "mode") == "file" then guard(os.remove, path) end' not in cp, \
    "预取仍先删旧包再改名"
assert "if os.rename(tmp, path) then" in cp and "guard(os.remove, tmp)" in cp

# 2) local_util 子进程回收：轮询非阻塞、最终阻塞 reap
lu = read("core/local_util")
assert "Err.safe(\"misc\", \"main.subproc.done\", nil, ffiutil.isSubProcessDone, pid, false)" in lu
assert "Err.safe(\"misc\", \"main.subproc.reap_final\", nil, ffiutil.isSubProcessDone, pid, true)" in lu

# 3) 漫画批量图片下载：子进程图片/错误原子落盘，超时半成品不会被当成功图片
pk = read("feature/cache/pack")
assert "local function write_image_file(out, data)" in pk
assert 'local tmp = out .. ".tmp"' in pk and "if okw and okc and os.rename(tmp, out) then return true end" in pk
assert "if not write_image_file(out, data) then write_download_err(errp, \"写入失败\") end" in pk
assert "local tmp = errp .. \".tmp\"" in pk and "if okw and okc and os.rename(tmp, errp) then return end" in pk
assert "guard(os.remove, job.out .. \".tmp\")" in pk and "guard(os.remove, job.errp .. \".tmp\")" in pk
assert "local t = p .. \".tmp\"" in pk and "if okw and okc and os.rename(t, p) then return end" in pk

# 4) 后台缓存：进度原子写并清理 .tmp
bg = read("session/bg_cache")
assert 'Safe.probe(os.remove, job.progress_file .. ".tmp")' in bg
assert 'local okw = f:write(string.format("next=%d ok=%d fail=%d end_index=%d",' in bg
assert "if not (okw and okc and os.rename(prog_file .. \".tmp\", prog_file)) then" in bg
assert "if ffiutil.isSubProcessDone(job.proc_pid, false) then" in bg

# 5) 壁纸同步：唯一结果路径、固定临时文件原子写与清理
wp = read("menus/update_wallpaper")
assert 'return Subproc.tmpPath("wallpaper_sync", "json")' in wp
assert "local function writeAtomicFixed(path, text)" in wp
assert "local function cleanTemp()" in wp and 'guard(os.remove, progress_path .. ".tmp")' in wp
assert 'guard(os.remove, result_path .. ".tmp")' in wp
assert "extra_paths = { progress_path, progress_path .. \".tmp\", result_path .. \".tmp\" }" in wp
assert "Subproc.writeAtomic" not in wp

# 6) 图标缓存、运行版本、章节 .used 戳原子写
ir = read("uikit/icon_registry")
assert 'local tmp = cp .. ".tmp"' in ir and "if not (okw and okc and os.rename(tmp, cp)) then Safe.probe(os.remove, tmp) end" in ir

sl = read("core/settings_log")
assert 'local vt = vpath .. ".tmp"' in sl and "if not (okw and okc and os.rename(vt, vpath)) then guard(os.remove, vt) end" in sl

chc = read("cache/chapter_cache")
assert 'local tmp = stamp .. ".tmp"' in chc and "if not (okw and okc and os.rename(tmp, stamp)) then Safe.safe(os.remove, tmp); return false end" in chc

# 7) 更新包拷贝：写/关失败清理半成品
up = read("menus/updater_package")
assert "local okc = wf:close()" in up and "if not okw or not okc then os.remove(dst); return false end" in up

# 8) 封面：raw error / 子进程结果原子写；在途清理覆盖 .tmp 与 raw error .tmp
cv = read("cache/cover_cache")
assert 'local tmp = p .. ".tmp"' in cv and "if not (okw and okc and os.rename(tmp, p)) then Safe.probe(os.remove, tmp) end" in cv
assert 'Safe.probe(os.remove, p .. ".tmp")' in cv
cvp = read("cache/cover_pipeline")
assert 'local rf = io.open(res_path .. ".tmp", "w")' in cvp
assert 'Safe.safe(os.remove, res_path .. ".tmp")' in cvp
assert "inflight_entry = LC.add_cleanup(scope, function()" in cvp
assert 'Safe.safe(os.remove, cc:rawErrPath(book, max_w, max_h) .. ".tmp")' in cvp
assert "services.subproc.track(pid, res_path, Timer.app_scope())" in cvp

# 9) 整本缓存/整书导出：先读回调结果再关 task scope，避免 cleanup 提前删结果/错误文件
co = read("feature/cache/cache_ops")
cseg = co[co.index("reapSubProcess(pid, user_aborted"):co.index("if user_aborted then")]
assert cseg.index("local err_text") < cseg.index("close_task()"), "整本缓存关闭 task 早于读取错误原因"
assert 'guard(os.remove, err_file .. ".tmp")' in co
assert "local okr, moved = guard(function() return os.rename(prog_file .. \".tmp\", prog_file) end)" in co
assert "local ep = err_file .. \".tmp\"" in co

dl = read("feature/cache/download")
dseg = dl[dl.index("local tag, payload"):]
assert dseg.index("local rf = io.open(res_file") < dseg.index("close_task()"), "整书导出关闭 task 早于读取结果文件"
assert "local okw = f:write(string.format(\"done=%d total=%d state=%s\"" in dl
assert "if not (okw and okc and os.rename(res_file .. \".tmp\", res_file)) then" in dl
assert "guard(os.remove, prog_file .. \".tmp\")" in dl

# 10) 通用子进程任务：进度原子写、取消阻塞回收
sp = read("core/subproc")
assert "local okw = f:write(text)" in sp and "if not (okw and okc and os.rename(tmp, prog_path)) then" in sp
assert 'Err.probe("misc", "cjob.reap", function() ffiutil.isSubProcessDone(pid, true) end)' in sp

# 11) 漫画打开：隔离 .part 时以真实 rename 结果判断，不再把 guard 恒真当成功
cmo = read("feature/cache/comic_open")
assert "if guard(os.rename" not in cmo, "comic_open 仍把 guard(os.rename) 返回值当 rename 结果"

print("review_fixes_round6=PASS")
PY
[ "$?" -eq 0 ] || fail "0.8.158 审查建议修复第六轮静态契约未通过"

echo "PASS: TC-378 static contracts"
