#!/bin/bash
# TC-157 0.6.287：287-E（开书链路 / 预取族 / 后台缓存搬出 main）的回流闸
#
# 为什么有这条用例：
#   0.6.287 把 main 剩下的 1600 行搬进 xread/session/ 四个模块，目标是 main ≤600。
#   这批改动有三类「很容易被下一批悄悄改回去」的地方：
#   1) 功能搬出去又搬回来，main 重新变胖；
#   2) 跨模块启动入口 startBg 被两边各写一份（bg_state 的 start_impl 注册丢了，
#      或 open_chapter 直接 require bg_cache 造成反向依赖）；
#   3) 搬移时把「模块级前向声明」和「local function 定义」写成两层同名 local，
#      前向把定义遮成 nil —— 0.6.287 真踩过（bg_cache:93 compare nil）。
set -u
# 0.7.0：默认根改成仓库内源码（原来硬编码开发机 /root/work/…，本机根本没有该目录，
# 这批复核用例长期只能靠 XREAD_SRC 手动指定才跑得起来）
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="${XREAD_SRC:-$(cd "$SCRIPT_DIR/../.." && pwd)/xread.koplugin}"
cd "$ROOT" || { echo "RESULT: FAIL; 源码目录不存在"; exit 0; }
export PYTHONPATH="$(cd "$SCRIPT_DIR/../lib" && pwd)${PYTHONPATH:+:$PYTHONPATH}"

python3 - "$ROOT" <<"PY"
import os, re

import sys
root = sys.argv[1]

def read(rel): return __import__("xread_contract").read_text(rel, root)

def nlines(t):
    return t.count("\n") + 1

def strip_comments(t):
    out = []
    for line in t.split("\n"):
        i = line.find("--")
        out.append(line if i < 0 else line[:i])
    return "\n".join(out)

main = read("main.lua")
host = read("xread/core/plugin_host.lua")
deps = read("xread/session/deps.lua")
mods = {
    "xread/session/bg_cache.lua": read("xread/session/bg_cache.lua"),
    "xread/session/prefetch.lua": read("xread/session/prefetch.lua"),
    "xread/session/open_chapter.lua": read("xread/session/open_chapter.lua"),
    "xread/session/open_book.lua": read("xread/session/open_book.lua"),
}

# ---------- 1) 模块形态与规模 ----------
assert deps.rstrip().endswith("return D"), "deps.lua 不是模块"
assert nlines(deps) >= 40, "deps.lua 内容被掏空"
for rel, t in mods.items():
    assert t.rstrip().endswith("return M"), f"{rel} 不是模块"
    assert "function M.setup(env)" in t, f"{rel} 缺 M.setup(env)"
    assert 'require("xread.session.deps")' in t, f"{rel} 没走 deps 收口"
assert nlines(mods["xread/session/open_chapter.lua"]) >= 500, "open_chapter 内容被掏空"
assert nlines(mods["xread/session/bg_cache.lua"]) >= 520, "bg_cache 内容被掏空"
assert nlines(mods["xread/session/prefetch.lua"]) >= 400, "prefetch 内容被掏空"
assert nlines(mods["xread/session/open_book.lua"]) >= 200, "open_book 内容被掏空"

# ---------- 2) main 不许把功能搬回来 ----------
n = nlines(main)
assert n <= 700, f"main.lua {n} 行超过棘轮 700（0.6.287 实测 466）"
for name in ("openAtChapter", "openBook", "_openChapterPrefetched", "_beginChapterSwitch",
             "_watchPlaceholderFill", "_prefetchCurrentContent", "_maybePrefetchAdjacentByPage",
             "_precachePrevChapter", "_prefetchAdjacentChapter", "_prefetchRecentChapters",
             "_bgFetchChapters", "startCacheMore", "cacheHintText",
             "countCachedAhead", "clearComicMark"):
    assert ("function XRead:%s(" % name) not in main, f"main 又把 {name} 写回来了"

# ---------- 3) 装配：四个 spec 都在，且只吃 XRead ----------
for name, mod in (("bg_cache", "xread.session.bg_cache"),
                  ("prefetch", "xread.session.prefetch"),
                  ("open_chapter", "xread.session.open_chapter"),
                  ("open_book", "xread.session.open_book")):
    assert re.search(r'name = "%s"' % name, host), f"plugin_host 没登记 {name} spec"
    assert 'module = "%s"' % mod in host, f"plugin_host 没把 {name} 指到 {mod}"
    assert re.search(r'name = "%s".*?deps = \{ "XRead" \}' % name, host), f"{name} 的 deps 不是只吃 XRead"

# ---------- 4) startBg / stopBg 的单向注册 ----------
bg = mods["xread/session/bg_cache.lua"]
oc = mods["xread/session/open_chapter.lua"]
assert "BG.stop_impl = stopBg" in bg, "bg_cache 没注册停止实现"
assert "BG.start_impl = startBg" in bg, "bg_cache 没注册启动实现"
assert "BG.start_impl" in oc, "open_chapter 的 startBg 转发没走 bg_state.start_impl"
assert 'require("xread.session.bg_cache")' not in oc, "open_chapter 反向 require 了 bg_cache（应走 bg_state）"
assert "BgState." not in strip_comments(bg), "bg_cache 里还有未定义的 BgState 引用（0.6.287 踩过）"

# ---------- 5) 搬移坑：前向声明不许遮住同名 local function ----------
code = strip_comments(bg)
assert code.count("local function _bgDirPrefetchCount()") == 1, "_bgDirPrefetchCount 定义应恰好一处"
assert "local _bgDirPrefetchCount\n" not in code, "bg_cache 又写了和 local function 同名的前向声明（会遮成 nil）"
assert "BG_DIR_PREFETCH_MAX" in code and "= 2" in code.split("BG_DIR_PREFETCH_MAX")[1][:20], \
    "BG_DIR_PREFETCH_MAX 常量没跟着搬进来"
pf = strip_comments(mods["xread/session/prefetch.lua"])
assert pf.count("local function _currentChapterPageRange(") == 1, "_currentChapterPageRange 应恰好一处 local 定义"
assert "local _currentChapterPageRange\n" not in pf, "prefetch 里 _currentChapterPageRange 又被前向声明遮住"

# ---------- 6) 新文件护栏 ----------
for rel, t in mods.items():
    c = strip_comments(t)
    assert "scheduleIn" not in c, f"{rel} 出现裸 scheduleIn（R5）"
    assert not re.search(r"UIManager\s*:\s*setDirty", c), f"{rel} 出现直呼 setDirty（R1）"
assert 'Timer.after("bg_cache.step"' in bg, "bg_cache 的自调度没走 Timer.after 具名键"
for key in ("open_book.comic_guard", "open_chapter.switch_toast",
            "open_chapter.switch_timeout", "open_chapter.placeholder_fill"):
    assert key in mods["xread/session/open_book.lua"] + oc, f"丢了定时器键 {key}"

# ---------- 7) 顺手修的两个存量 nil 崩溃不许回退 ----------
assert "openHtmlModule().open(Mod232.ctx, self, path, after_open)" in main, \
    "OpenHtml 懒加载被改回裸调用（0.6.287 前的存量 nil 崩溃）"
assert 'require("xread.home.home_view").update_hero(hero2)' in read("xread/home/hero_info.lua"), \
    "hero_info 的 MiuiHome 懒加载被改回裸调用"

print("session=%d deps=%d main=%d" % (len(mods), nlines(deps), n))
PY

rc=$?
if [ $rc -ne 0 ]; then
    echo "RESULT: FAIL; 0.6.287 开书链路/预取族/后台缓存外移契约未通过"
    exit 0
fi
echo "RESULT: PASS"
