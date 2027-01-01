#!/bin/bash
# TC-375 0.8.156 审查建议修复第三轮：缓存分片口径、临时文件清理、更新包边界、书架管理异步收口
CASE_ID="375_08156_review_fixes_round3"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-375 0.8.156 审查建议修复第三轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(key): return C.read_text(key, plugin)

# 1) 章节缓存：has 与 get 的剥头正文长度口径一致；坏片/错片读取时删除自愈；rename 失败走删旧+改名而非截断直写
cc = read("cache/chapter_cache")
has_src = cc[cc.index("function ChapterCache:has"):cc.index("function ChapterCache:get")]
assert "(tonumber(attr.size) or 0) - #first - 1 < MIN_BYTES" in has_src, "has 仍未校验剥头后正文字节数"
get_src = cc[cc.index("function ChapterCache:get"):cc.index("function ChapterCache:put")]
assert get_src.count("Safe.probe(os.remove, path)") >= 5, "get 命中坏片/错片时未删除自愈"
assert "Safe.probe(os.remove, path)\n    if not os.rename(tmp, path) then" in cc, "put 回退仍直接截断目标文件"
assert 'io.open(path, "w")' not in cc[cc.index("function ChapterCache:put"):], "put 仍存在直接写最终路径"

# 2) 子进程 scope 清理：watch/client_task/update_jobs 一并清理进度/结果临时文件
sp = read("core/subproc")
assert "local function bind_cleanup(scope, pid, path, extra_paths)" in sp
assert "extra_paths = { prog_path, prog_path .. \".tmp\" }" in sp
assert 'Err.probe("misc", "cjob.rmpt", os.remove, prog_path .. ".tmp")' in sp
uj = read("menus/update_jobs")
assert "path = path, extra_paths = { progress_path }" in uj, "更新安装 watch 未登记 progress 临时文件清理"
dl = read("feature/cache/download")
assert 'SHARED.services.subproc.track(pid, prog_file, task_scope)' in dl
assert "guard(os.remove, res_file)" in dl and "guard(os.remove, prog_file .. \".tmp\")" in dl
co = read("feature/cache/cache_ops")
assert "guard(os.remove, err_file)" in co and "guard(os.remove, prog_file .. \".tmp\")" in co

# 3) 更新包：解压数量/单文件/总量上限；本地包与归档原子写入且失败保留源包；packages.txt 原子覆盖
up = read("menus/updater_package")
for token in (
    "local MAX_ARCHIVE_ENTRIES = 5000",
    "local MAX_ARCHIVE_ENTRY_BYTES = 4 * 1024 * 1024",
    "local MAX_ARCHIVE_TOTAL_BYTES = 64 * 1024 * 1024",
    "if #entries >= MAX_ARCHIVE_ENTRIES then error(\"更新包文件数量过多，已拒绝安装\", 0) end",
    "if esz > MAX_ARCHIVE_ENTRY_BYTES then",
    "if declared_total > MAX_ARCHIVE_TOTAL_BYTES then",
    "if #content > MAX_ARCHIVE_ENTRY_BYTES then",
    "if staged_total > MAX_ARCHIVE_TOTAL_BYTES then",
    'local archive_tmp = archive_path .. ".part"',
    'local tmp = dst .. ".xup_copy"',
    "if copyFile(src, tmp) and atomicReplace(tmp, dst) then",
    'logger.warn("xread updater: keep local package at", tostring(src))',
    'local tmp = root .. "/packages.txt.tmp"',
    'if not (okw and okc and os.rename(tmp, root .. "/packages.txt")) then probe(os.remove, tmp) end',
    'not n:match("^%.+$")',
):
    assert token in up, "更新包边界修复缺少: " + token
assert 'io.open(archive_path, "wb")' not in up, "归档仍直接写最终路径"
local_apply = up[up.index("function Updater:applyLocalPackage"):]
assert 'io.open(dst, "wb")' not in local_apply and 'io.open(src, "rb")' not in local_apply, "本地包复制仍直接覆盖最终文件"
assert up.count("io.open(root .. \"/packages.txt\", \"w\")") == 0, "packages.txt 仍非原子写"

# 4) 书架管理：回调绑定 home scope/alive；移动分组成功刷新本地书架缓存并提示
sv = read("menus/server")
assert "local function home_scope_alive()" in sv
seg = sv[sv.index("function api.showShelfManage(self)"):sv.index("function api._showShelfManageDialog")]
for token in ("if not alive() then return end", "{ scope = sc }", "{ timeout = 20, scope = sc }"):
    assert token in seg, "书架管理入口未绑定 home scope: " + token
assert "local home_sc, home_alive = home_scope_alive()" in sv
seg = sv[sv.index("local function doMoveGroup"):]
seg = seg[:seg.index("local del_btn")]
for token in ("if not dialog_alive() then return end", "{ scope = home_sc }", "return c:getBookshelf()",
              "self.meta_cache:putShelf(fresh)", "MessageBox.toast"):
    assert token in seg, "移动分组成功收口缺少: " + token
assert "if not ok_m then return { okm = false } end" in seg, "移动分组未区分写入失败与刷新失败"

# 5) 缓存管理：面板关闭后异步占用统计/清缓存回调不再刷新已关闭弹窗
ca = read("menus/cache")
assert "local panel_closed = false" in ca
assert "if panel_closed then return end\n            panel_closed = true\n            local d = dialog\n            if d then Repaint.close(d) end" in ca
assert "local function refreshDialog(region)\n            if panel_closed then return end" in ca
assert "local function refreshUsage()\n            if panel_closed then return end" in ca

print("review_fixes_round3=PASS")
PY
[ "$?" -eq 0 ] || fail "0.8.156 审查建议修复第三轮契约未通过"

case_finish
