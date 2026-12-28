#!/bin/bash
# TC-156 0.6.286：286-C（BG 收归 bg_state）+ 286-D（书架/目录 UI 壳外移）的回流闸
#
# 为什么有这条用例：
#   0.6.286 把 main 的两块「共享可变状态」和「大段 UI 壳」搬出去，这两件事都能被下一批悄悄改回去——
#   1) 后台静默缓存的句柄 BG 曾是 main 的模块级局部表，靠 mount 实参分发给 quick 层；
#      现在归 xread/bg_state 所有，若有人又在 main 里 `local BG = { job = nil }` 并注入，就退回去了。
#   2) 书架九宫格 / 书架目录 / 阅读器目录 共 391 行搬进 xread/host/，若有人搬回 main，
#      main 又会涨回 2500 行，且新文件的定时器/重绘护栏（R5/R1）会被绕过。
set -u
CASES_DIR="$(cd "$(dirname "$0")" && pwd)"
# 0.7.0：默认根改成仓库内源码（原来硬编码开发机 /root/work/…，本机根本没有该目录，
# 这批复核用例长期只能靠 XREAD_SRC 手动指定才跑得起来）
ROOT="${XREAD_SRC:-$(cd "$(dirname "$0")/../.." && pwd)/xread.koplugin}"
cd "$ROOT" || { echo "RESULT: FAIL; 源码目录不存在"; exit 0; }

PYTHONPATH="$CASES_DIR/../lib${PYTHONPATH:+:$PYTHONPATH}" python3 - "$ROOT" <<"PY"
import os, re

import sys
root = sys.argv[1]

def read(rel): return __import__("xread_contract").read_text(rel, root)

def nlines(t):
    return t.count("\n") + 1

main  = read("main")
host  = read("core/plugin_host")
close = read("quick/close")
rpage = read("quick/reader_page")
bg    = read("core/bg_state")
sh    = read("host/shelf_ui")
cat   = read("host/catalog")

# ---------- 1) bg_state：句柄的唯一所有者 ----------
for name in ("function M.get()", "function M.set(job)", "function M.clear()",
             "function M.active()", "function M.stop(reason)"):
    assert name in bg, f"bg_state 缺契约方法：{name}"
assert re.search(r"^local M = \{ job = nil", bg, re.M), "bg_state 的 job 不是模块级唯一句柄"
assert "local fn = M.stop_impl" in bg, "bg_state.stop 没有走 stop_impl 注册表"
assert bg.rstrip().endswith("return M"), "bg_state 不是模块"

# main 侧：0.6.288 起 main 连别名都不留（后台缓存段 287 已整段搬走，main 没有 BG.job 读者）
assert 'require("xread.core.bg_state")' not in main, "main 又 require 了 bg_state（句柄应只在 bg_cache / quick 层持有）"
assert "local BG = {" not in main, "main 又自己造了 BG 表（应归 bg_state）"
assert "local BG = BgState" not in main, "main 又把 BG 别名加回来了"
# 0.6.287：后台缓存整段已搬进 xread/session/bg_cache.lua，注册动作跟着走
bgc = read("session/bg_cache")
# 0.6.287：bg_cache 走 session/deps 收口，BG 从 D.BG 取；两条路径都算合规
assert ('local BG = require("xread.core.bg_state")' in bgc) or ('require("xread.session.deps")' in bgc and "D.BG" in bgc), \
    "bg_cache 没拿到 bg_state 句柄（既不直接 require，也不走 deps）"
assert "BG.stop_impl = stopBg" in bgc, "bg_cache 没有把停止实现注册进 bg_state"
assert "BG.start_impl = startBg" in bgc, "bg_cache 没有把启动实现注册进 bg_state"
assert "BgState.stop_impl = stopBg" not in main, "main 又抢着注册 stop_impl（应归 bg_cache）"
assert "BG.stop_impl" not in main and "BG.start_impl" not in main, "main 又抢着注册 start/stop 实现（应归 bg_cache）"

# ---------- 2) quick 层直接找 bg_state，不再吃 env 注入 ----------
assert 'local BG = require("xread.core.bg_state")' in close, "quick/close 没有直接 require bg_state"
assert "local stopBg = BG.stop" in close, "quick/close 没有把 BG.stop 当 stopBg 用"
for bad in ("env.BG", "env.stopBg"):
    assert bad not in close, f"quick/close 又回去读 {bad}"
assert "env.stopBg" not in rpage, "quick/reader_page 又读 env.stopBg（该键已不注入）"

# plugin_host 的 quick_actions 依赖面必须已经收缩
m = re.search(r"feature_quick_actions.*?deps = \{(.*?)\}", host, re.S)
assert m, "plugin_host 找不到 feature_quick_actions 的 deps"
qdeps = m.group(1)
for bad in ('"BG"', '"stopBg"'):
    assert bad not in qdeps, f"feature_quick_actions 又把 {bad} 写回 deps"

# ---------- 3) 两个 host 模块：契约 + 归属 ----------
for name in ("function api.showMiuiShelfGrid(self, books, page, cover_paths)",
             "function api.showBookCatalog(self, book, cover_path, page)"):
    assert name in sh, f"shelf_ui 缺方法：{name}"
for name in ("function api.showReaderCatalog(self, page, order)",
             "function api.queueCatalogJump(self, view, book, chapters, i)",
             "function api.jumpToChapterFromCatalog(self, view, book, chapters, i)",
             "function api.showCatalog(self, book, chapters, dur_index, page, cover_path, order, opts)"):
    assert name in cat, f"catalog 缺方法：{name}"
assert sh.rstrip().endswith("return M") and cat.rstrip().endswith("return M"), "host 模块不是模块"
# 0.8.96：shelf_ui 删除 show 后的重复 prepareCovers 段，172 行仍保留完整书架/目录 UI 壳。
assert nlines(sh) >= 160 and nlines(cat) >= 230, "host 模块行数异常，疑似被掏空"

# main 里不许再有这些方法定义（搬出去就不许搬回来）
for name in ("function XRead:showMiuiShelfGrid(", "function XRead:showBookCatalog(",
             "function api.showReaderCatalog(self", "function api.queueCatalogJump(self",
             "function api.jumpToChapterFromCatalog(self", "function api.showCatalog(self"):
    assert name not in main, f"main 又把 {name} 写回来了"

# 装配：plugin_host 必须登记这两个 spec，否则运行期方法根本不存在
for name, mod in (("shelf_ui", "xread.host.shelf_ui"), ("catalog", "xread.host.catalog")):
    assert re.search(r'name = "%s"' % name, host), f"plugin_host 没登记 {name} spec"
    assert 'module = "%s"' % mod in host, f"plugin_host 没把 {name} 指到 {mod}"

# ---------- 4) 新文件的护栏：定时器走 Timer，重绘走 Repaint ----------
def strip_comments(t):
    out = []
    for line in t.split("\n"):
        i = line.find("--")
        out.append(line if i < 0 else line[:i])
    return "\n".join(out)

for rel, txt in (("host/shelf_ui", sh), ("host/catalog", cat)):
    code = strip_comments(txt)
    assert "scheduleIn" not in code, f"{rel} 出现裸 scheduleIn（R5）"
    assert not re.search(r"UIManager\s*:\s*setDirty", txt), f"{rel} 出现直呼 setDirty（R1）"
    assert "Timer.after(Timer.key_for(self," in txt, f"{rel} 的延时没走 Timer.after 具名键"
    assert ('require("xread.core.timer")' in txt or 'require("xread.core." .. "timer")' in txt), f"{rel} 没 require xread.core.timer"

for key in ("shelf.catalog_cover",):
    assert key in sh, f"shelf_ui 丢了定时器键 {key}"
assert "shelf.return_home" not in sh, "shelf_ui 不应再保留返回首页延迟重建定时器"
for key in ("catalog.jump_debounce", "catalog.switch_fallback"):
    assert key in cat, f"catalog 丢了定时器键 {key}"

# ---------- 5) 搬走后 main 的死 require 已清 ----------
for line in ('local Layout = require("xread.uikit.layout")',
             'local MiuiShelf = require("xread.uikit.full_shelf_view")',
             'local BookMap = require("xread.uikit.book_map")',
             'local CatalogView = require("xread.book.catalog_view")'):
    assert line not in main, f"main 还留着死 require：{line}"

# ---------- 6) main 行数棘轮 ----------
n = nlines(main)
assert n <= 2200, f"main {n} 行超过棘轮 2200（0.6.286 实测 2136）"

print("bg_keys=%d shelf_ui=%d catalog=%d main=%d" % (nlines(bg), nlines(sh), nlines(cat), n))
PY

rc=$?
if [ $rc -ne 0 ]; then
    echo "RESULT: FAIL; 0.6.286 状态外移 / UI 壳外移契约未通过"
    exit 0
fi
echo "RESULT: PASS"
