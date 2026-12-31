#!/bin/bash
# TC-379 0.8.159 审查建议修复第七轮：写/关双校验、更新包落盘先校验后替换、预取子进程回收与临时文件清理
CASE_ID="379_08159_review_fixes_round7"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-379 0.8.159 审查建议修复第七轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(key): return C.read_text(key, plugin)

# 1) 更新包：write/close 双校验；先校验 .part 大小与 MD5 再替换旧包；packages/暂存/journal close 校验
up = read("menus/updater_package")
assert "local wrote = f:write(body); local closed = f:close()" in up
assert "if not wrote or not closed then drop_tmp(" in up
assert "local function drop_tmp(err) probe(os.remove, archive_tmp); error(err, 0) end" in up
assert "if manifest.package_size and #body ~= tonumber(manifest.package_size) then drop_tmp(\"更新包大小不符\") end" in up
assert "if want_md5 and tostring(localMd5(archive_tmp) or \"\"):lower() ~= want_md5 then drop_tmp(\"更新包校验不符\") end" in up
assert "localMd5(archive_path)" not in up, "更新包仍在替换旧包后才做 MD5 校验"
seg_start = up.index("local archive_tmp = archive_path")
seg = up[seg_start:up.index("local okall, changed, skipped = guardText", seg_start)]
assert seg.index("localMd5(archive_tmp)") < seg.index("os.rename(archive_tmp, archive_path)"), \
    "更新包未在替换 archive_path 之前校验 .part"
assert "local okc = w and w:close()" in up and "if not (okw and okc and os.rename(tmp, root .. \"/packages.txt\")) then" in up
assert "local wok = ef and ef:write(content)" in up and "local cok = ef and ef:close()" in up
assert "local wrote_staged = wok and cok" in up
assert "local jc = jf and jf:close()" in up and "if not (jw and jc and os.rename(jtmp, journal_path)) then" in up

# 2) 通用缓存/原子写：忽略 close 失败可能把截断文件 rename 成正式文件
jc = read("data/json_cache")
assert "local okw = f:write(payload)" in jc and "local okc = f:close()" in jc and "if not (okw and okc) then" in jc

chc = read("cache/chapter_cache")
assert "local okw = f:write(payload)" in chc and "local okc = f:close()" in chc and "if not (okw and okc) then" in chc

lu = read("core/local_util")
assert "local closed = f:close()" in lu and "if not ok or not closed or os.rename(tmp, path) == nil then" in lu

sp = read("core/subproc")
assert "local okc = f:close()" in sp and "if not ok or not okc or os.rename(tmp, path) == nil then" in sp

# 3) 封面：源图与 bb8 均校验 write+close，失败清理临时文件
cv = read("cache/cover_cache")
assert "local wok = f:write(data); local cok = f:close()" in cv
assert "if not (wok and cok) then os.remove(tmp); return nil, \"cannot write temp\" end" in cv
assert "local wok = rf:write(ffi.string(out.data, max_w * max_h))" in cv
assert "local cok = rf:close()" in cv and "bb8_ok = wok ~= nil and cok" in cv

# 4) 壁纸同步：图片写盘校验 write+close，失败按下载失败处理
wp = read("menus/wallpaper_sync")
assert "local closed = f:close()" in wp and "if not wrote or not closed then" in wp

# 5) 后台缓存：章节 HTML 追加校验 write+close，失败计入失败而不是当作已缓存
bg = read("session/bg_cache")
assert bg.count("local wok, cok = false, false") >= 2
assert bg.count("if f then wok = f:write(chapterBlock(ch.title or (\"第\" .. i .. \"章\"), content)); cok = f:close() end") >= 2
assert bg.count("if not (wok and cok) then") >= 1 and bg.count("if wok and cok then") >= 1
assert "xread bg worker chapter append failed" in bg and "xread bg cache chapter append failed" in bg

# 6) 漫画预取：子进程回收与 .part/.part.txt 清理统一收口；生命周期关闭阻塞回收；async 回收用 app scope 且退出后再删文件
cp = read("feature/cache/comic_open_prefetch")
assert "local function stopPartWorker(pid, part, block)" in cp
assert "if not pid then clean(); return end" in cp
assert 'if part then guard(os.remove, part); guard(os.remove, part .. ".txt") end' in cp
assert "if block then guard(ffiutil.isSubProcessDone, pid, true); clean(); return end" in cp
assert "if ok and done then clean(); return end" in cp
assert 'Timer.fire("cache.comic", 0.4, reap, Timer.app_scope())' in cp
assert 'stopPartWorker(job.pid, job.part, reason == "lifecycle_close")' in cp
assert "LocalUtil.reapSubProcessAsync" not in cp and "Timer.book_scope()" not in cp
assert "if job.part then\n        guard(os.remove, job.part)" not in cp, "取消时在子进程退出前就删除 .part"

# 7) 回归守护：Subproc.write 仍保持原子 rename（现在包含 close 校验）
assert "if not ok or not okc or os.rename(tmp, path) == nil then" in sp

print("review_fixes_round7=PASS")
PY
[ "$?" -eq 0 ] || fail "0.8.159 审查建议修复第七轮静态契约未通过"

echo "PASS: TC-379 static contracts"
