#!/bin/bash
# TC-281 0.8.47：修复检查更新异常退出——取消关于页在途异步 HTTP 子进程，避免 Kindle 多子进程并发
CASE_ID="281_0843_update_fork_cancel"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-281 0.8.47 检查更新子进程取消"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta.lua")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta.lua 不一致"

aa = read("xread/net/async_http.lua")
for token in (
    "function Async.cancel(req)",
    "req.cancelled = true",
    "if req.cancelled or (scope and not scope.alive) then return end",
    "req.pid, req.path, Async._active = pid, path, req",
    "ffiutil.terminateSubProcess(pid)",
    "return req",
):
    assert token in aa, "async_http 取消失效: %s" % token

up = read("xread/menus/update.lua") + read("xread/menus/update_about.lua")
jobs = read("xread/menus/update_jobs.lua")
for token in (
    "function api.cancelAboutFetch(self)",
    "if req and D.AsyncHttp and type(D.AsyncHttp.cancel) == \"function\" then",
):
    assert token in jobs, "update_jobs.lua 取消失效: %s" % token
for token in (
    "if self._about_fetch_token ~= fetch_token or not self._about_panel then return end",
    "if not self._about_panel or self._about_server_fetching then return end",
    "if self._about_fetch_req == req then self._about_fetch_req = nil end",
    "self._about_fetch_req = req",
    "guard(function() SHARED.services.update.confirmUpdate(self, reuse_box) end)",
):
    assert token in up, "update.lua 取消/异常兜底缺失: %s" % token
assert up.count("UpdateJobs.cancelAboutFetch(self)") >= 3, "关闭关于页/开始检查更新前未取消在途版本请求"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/net/async_http.lua", "xread/menus/update.lua", "xread/menus/update_jobs.lua", "dev/autotest_home_flow.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0843_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.8.47 取消契约未通过"

emu_start "home" "async_http_cancel"
emu_wait_mark "flow=async_http_cancel done" 30
assert_no_fatal
grep -q "async_cancel cancelled=true callback=false active=false" "$EMU_LOG" \
    || fail "AsyncHttp.cancel 未终止子进程/suppress 回调"
emu_stop

case_finish
emu_stop