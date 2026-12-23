#!/bin/bash
# TC-296 0.8.58 统一页面生命周期协议：
# ① core/lifecycle.lua 提供页面/会话 scope、清理与 suspend/resume；
# ② Timer/Poll/Subproc/AsyncHttp 支持 scope 绑定并在失效时撤销任务；
# ③ 开书/切章/预取/后台缓存/关书/目录/首页/自动休眠接入生命周期；
# ④ 生产代码规模、静态依赖边与核心模块语法受约束。
CASE_ID="296_0858_page_lifecycle"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-296 0.8.58 统一页面生命周期协议"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, re, subprocess
from pathlib import Path
from xread_baseline import BASELINE, VERSION, VERSION_LINE

plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return (plugin / rel).read_text(encoding="utf-8")

assert VERSION == "0.8.58" and VERSION_LINE in read("_meta.lua"), f"版本不一致: {VERSION}"
assert BASELINE["prod_files"] == 163, "生产文件基线异常"
assert BASELINE["prod_lines_baseline"] == 39952 and BASELINE["prod_lines_ceiling"] == 40000, "行数基线异常"
assert BASELINE["dep_edges_max"] == 667, "依赖边基线异常"

life = read("xread/core/lifecycle.lua")
for api in ("function M.open", "function M.acquire", "function M.current", "function M.alive", "function M.bind",
            "function M.add_cleanup", "function M.close", "function M.close_key",
            "function M.close_all", "function M.suspend", "function M.resume",
            "function M.stats", "function M.epoch"):
    assert api in life, f"lifecycle 缺少接口: {api}"

main = read("main.lua")
for token in ('require("xread.core.lifecycle")', "SHARED.services.lifecycle", "Lifecycle.close_all"):
    assert token in main, f"main 缺少生命周期接线: {token}"

checks = {
    "xread/core/timer.lua": ("scope", "scope._cleanups"),
    "xread/core/poll.lua": ("scope", "UIManager:unschedule"),
    "xread/core/subproc.lua": ("opts.scope", "bind_cleanup"),
    "xread/net/async_http.lua": ("opts.scope", "Async.cancel"),
    "xread/session/open_book.lua": ('L.open("book"', "L.bind"),
    "xread/session/open_chapter.lua": ('L.open("chapter"', "L.alive"),
    "xread/session/prefetch.lua": ("_life_cleanup", "current(\"book\")"),
    "xread/session/bg_cache.lua": ("job.scope", "_life_cleanup"),
    "xread/quick/close.lua": ('LC.close_key("chapter"', 'LC.close_key("book"'),
    "xread/menus/autosleep.lua": ("lc.suspend", "lc.resume"),
    "xread/host/catalog.lua": ('LC.open("catalog"', "lifecycle_scope"),
    "xread/book/catalog_view.lua": ("_closeLifecycle", "lifecycle_scope"),
    "xread/home/home_screen.lua": ('LC.acquire("home"', "lscope"),
    "xread/home/home_ticker.lua": ("hscope",),
    "xread/feature/cache/comic_open.lua": ("open_ctx.scope",),
    "xread/feature/cache/comic_open_prefetch.lua": ("job.scope", "_life_cleanup"),
}
for rel, tokens in checks.items():
    text = read(rel)
    for token in tokens:
        assert token in text, f"{rel} 缺少生命周期标记: {token}"

prod = list((plugin / "xread").rglob("*.lua")) + [plugin / "main.lua", plugin / "_meta.lua"]
lines = sum(len(p.read_text(encoding="utf-8").splitlines()) for p in prod)
assert len(prod) == BASELINE["prod_files"] and lines == BASELINE["prod_lines_baseline"], f"生产代码统计异常: {len(prod)} 文件 / {lines} 行"

lj = "/opt/koreader/lib/koreader/luajit"
for p in prod:
    r = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % p], capture_output=True, text=True)
    assert r.returncode == 0, f"语法错误 {p.relative_to(plugin)}: {r.stderr}"
print(f"lifecycle_0858=1 files={len(prod)} lines={lines}")
PY
[ "$?" -eq 0 ] || fail "0.8.58 生命周期契约未通过"

LTMP="$(mktemp /tmp/xread_lifecycle_test.XXXXXX.lua)"
trap 'rm -f "$LTMP"' EXIT
cat >"$LTMP" <<'LUA'
package.path="./?.lua;"..package.path
local L=require("xread.core.lifecycle")
local p=L.open("book","book")
local c=L.open("chapter","chapter",p)
local n=0
L.add_cleanup(c,function() n=n+1 end)
local f=L.bind(c,function() n=n+10; return n end)
assert(f()==10)
L.close(p,"test")
assert(not L.alive(p) and not L.alive(c))
assert(f()==nil)
assert(n==11)
local p2=L.open("book","book")
assert(L.acquire("book","book")==p2)
assert(L.current("book")==p2)
assert(L.current("missing")==nil)
L.suspend("sleep")
assert(not L.alive(p2))
L.resume()
local p3=L.open("book","book")
assert(L.alive(p3))
L.close_all("exit")
assert(L.stats().skipped>=1)
print("lifecycle_unit=PASS")
LUA
( cd "$PLUGIN_SRC" && /opt/koreader/lib/koreader/luajit "$LTMP" ) || fail "生命周期协议单元测试未通过"

case_finish