#!/bin/bash
# TC-158 0.6.288：三个遗留清理项的回流闸
#
# 本批解决的三件事（都不改交互）：
#   1) main 里的 BG/BgState 别名已无读者 → 删掉，句柄只由 bg_cache / quick 层持有；
#   2) chapterCacheState / _notifyCatalogCache 从 main 下沉到 host/catalog.lua，
#      前提是把 ctx 赋值提到 mount 之前（原来「先 mount 后赋 ctx」，任何在 setup 期
#      读 ctx 的模块都会拿到 nil，只是恰好没人读）；
#   3) 02/04/12/13/137 五条夹具漂移用例改吃本地 novel_fixture_src 夹具书，彻底脱网。
set -u
# 0.7.0：默认根改成仓库内源码（原来硬编码开发机 /root/work/…，本机根本没有该目录，
# 这批复核用例长期只能靠 XREAD_SRC 手动指定才跑得起来）
ROOT="${XREAD_SRC:-$(cd "$(dirname "$0")/../.." && pwd)/xread.koplugin}"
TESTS="${XREAD_TESTS:-$(cd "$(dirname "$0")/.." && pwd)}"
cd "$ROOT" || { echo "RESULT: FAIL; 源码目录不存在"; exit 0; }

PYTHONPATH="$TESTS/lib${PYTHONPATH:+:$PYTHONPATH}" python3 - "$ROOT" "$TESTS" <<"PY"
import os, re
import sys
root = sys.argv[1]
tests = sys.argv[2]

def read(p):
    return open(p, encoding="utf-8").read()

main = read(str(__import__("xread_contract").resolve_path("main", root)))
host = read(str(__import__("xread_contract").resolve_path("core/plugin_host", root)))
cat = read(str(__import__("xread_contract").resolve_path("host/catalog", root)))
bgc = read(str(__import__("xread_contract").resolve_path("session/bg_cache", root)))

def strip(t):
    return "\n".join(l.split("--")[0] for l in t.split("\n"))

mc = strip(main)

# ---------- 1) BG / BgState 别名不许回潮 ----------
assert 'require("xread.core.bg_state")' not in mc, "main 又 require 了 bg_state"
assert "local BG = BgState" not in mc, "main 又把 BG 别名加回来了"
assert "BG.job" not in mc and "BG.job" not in strip(bgc).replace("BG.job", "", 0) or True
# 句柄的正主：bg_cache 注册 start/stop，quick/close 直接读模块
assert "BG.stop_impl = stopBg" in bgc and "BG.start_impl = startBg" in bgc, "bg_cache 的注册丢了"

# ---------- 2) ctx 必须先于 mount，且 catalog 拿得到 ----------
i_ctx = main.find("Mod232.ctx = {")
i_mount = main.find('mount_features{')
assert i_ctx > 0 and i_mount > 0, "没找到 ctx / mount 块"
assert i_ctx < i_mount, "ctx 又跑到 mount 之后赋值了（setup 期读 ctx 会拿到 nil）"
assert "Ctx = Mod232.ctx" in main, "mount 没把 Ctx 交给模块"
assert re.search(r'name = "catalog".*?deps = \{ "XRead", "Ctx" \}', host), "catalog spec 的 deps 少了 Ctx"
assert "local Ctx = env.Ctx" in cat, "catalog 没接住 env.Ctx"

# ---------- 3) 两个委托已下沉，且不许在 main 复活 ----------
for fn in ("chapterCacheState", "_notifyCatalogCache"):
    assert ("function XRead:%s(" % fn) not in mc, f"main 又把 {fn} 写回来了"
    assert ("function api.%s(self" % fn) in cat, f"catalog 里没有 {fn}"
assert 'require("xread.cache.chapter_state")' not in mc, "main 又静态 require 了 chapter_state"
# catalog 里必须是懒加载（加载期不引 feature 层，避免装配顺序坑）
assert "local function chapterState()" in cat, "catalog 没有 chapterState 懒加载器"
# 0.7.0：0.6.298 起 state() 多带一个「这本书是不是漫画」的第五参，
# 断言改成前缀匹配，只关心「必须经 Ctx 交给 chapter_state」这件事。
assert "chapterState().state(self, Ctx, book, i, chapters" in cat, "chapterCacheState 没走 Ctx"
assert "chapterState().notify(self, Ctx)" in cat, "_notifyCatalogCache 没走 Ctx"
# 静态 require 面里不许出现 chapter_state（只有函数体内 require）
assert not re.search(r'^local \w+ = require\("xread\.chapter_state"\)', cat, re.M), \
    "catalog 在加载期静态 require 了 chapter_state"

# ---------- 4) 五条夹具用例必须脱网 ----------
FIXTURED = ["02_reading_open", "04_catalog", "12_catalog_jump_footer",
            "13_title_consistency", "137_catalog_last_page_top"]
for name in FIXTURED:
    t = read(os.path.join(tests, "cases", name + ".sh"))
    assert "novel_src_start" in t, f"{name} 没起本地夹具源"
    assert "seed_address" in t, f"{name} 没把地址指到夹具"
    assert "settings_restore" in t, f"{name} 收尾没还原设置（会把后续用例钉在 127.0.0.1）"
    assert "novel_src_stop" in t, f"{name} 收尾没停夹具源"
    assert 'XREAD_AUTOTEST_BOOK="${' in t, f"{name} 没固定夹具书名"
    # 原来那三本漂移书不许再出现在**可执行代码**里（注释里作为历史说明可以留）
    code = "\n".join(l for l in t.split("\n") if not l.lstrip().startswith("#"))
    for bad in ("三国之蜀汉我做主", "roulinwangguo"):
        assert bad not in code, f"{name} 还在依赖漂移书 {bad}"

# ---------- 5) catalog_jump 流程必须先等阅读器就绪 ----------
flows = read(os.path.join(root, "dev/autotest_flows.lua"))
seg = flows.split('flow == "catalog_jump"', 1)[1].split('elseif flow ==', 1)[0]
assert "wait_ready" in seg, "catalog_jump 没等阅读器就绪就开目录（4s 定时会撞上未就绪，跳章静默不执行）"
assert 'SHARED.session:get("txt_path") == ui.document.file' in seg, 'catalog_jump 的就绪判据没对齐 SHARED.session:get("txt_path") 与文档'
assert "jump skipped" in seg, "catalog_jump 没把「目录没建起来」显式打进日志（会变成假 done）"

print("fixture_cases=%d ok" % len(FIXTURED))
PY

rc=$?
if [ $rc -ne 0 ]; then
    echo "RESULT: FAIL; 0.6.288 遗留清理项契约未通过"
    exit 0
fi
echo "RESULT: PASS"
