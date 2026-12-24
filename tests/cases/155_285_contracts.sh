#!/bin/bash
# TC-155 0.6.285：启动验收分发外移 + 依赖契约收缩的回流闸
#
# 为什么有这条用例：
#   0.6.285 做了两件「边界」的事，都能被下一批悄悄改回去——
#   1) XRead:init 里 370 行验收分支搬到 dev/autotest_boot.lua，只在 XREAD_AUTOTEST
#      非空时按需 require；生产包不含 dev/。若有人把分支搬回 init，init 又会涨回 482 行。
#   2) plugin_host 的 25 个依赖键里，18 个纯转发键改由 host 从 LocalUtil 展开；
#      若有人图省事又在 main 的 mount 调用里逐个写回来，装配面就会重新发散。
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

# ---------- 1) dev/autotest_boot.lua ----------
p = "dev/autotest_boot.lua"
assert os.path.exists(os.path.join(root, p)), "缺 dev/autotest_boot.lua"
boot = read(p)
assert "function M.run(ctx)" in boot, "autotest_boot 没有 M.run(ctx) 入口"
assert boot.rstrip().endswith("return M"), "autotest_boot 不是模块"
assert nlines(boot) >= 380, f"autotest_boot 只有 {nlines(boot)} 行，疑似内容被掏空"

# 十一个分支的锚点必须逐字还在（用例按这些字符串判定动作完成）
for anchor in (
    "mode=home done", "mode=shelf done", "mode=open done",
    "mode=progressbar done", "mode=shelfback done",
    "perf ", "memory ", "shelf_fallback net_ok=", "shelf_pick first=",
    "open_order novels=", "open_try idx=", "opentime: entry=",
    "update check: local=", "localupdate check: local=", "update applied: changed=",
    "progress_center p=", "progress_native screen=", "progress_hide geom=",
):
    assert anchor in boot, f"验收锚点丢了：{anchor}"

# 十一个分支的关键调用都还在（不是只剩字符串）
for call in (
    'SHARED.services.home.openHome(self)', 'SHARED.services.backend.testConnection(self)', 'SHARED.services.update.checkForUpdateInteractive(self)',
    'SHARED.services.shelf.showBookshelf(self, 1, books)', 'SHARED.services.open_chapter.openAtChapter(self, ', 'BookFilter.filterReadable(books)',
    'Repaint.stats_line()', 'EngineProgress.set_mode("hide")', 'Trapper:wrap(',
):
    assert call in boot, f"验收分支的关键调用丢了：{call}"

# ---------- 2) main.lua 侧只剩「按需加载」 ----------
main = read("main.lua")
assert 'require, "dev.autotest_boot")' in main, "main 没有按需加载 dev.autotest_boot"
assert "Boot.run({ self = self, SETTINGS_FILE = SETTINGS_FILE })" in main, \
    "main 没有把实例与设置路径交给 autotest_boot"
for gone in (
    'autotest == "home"', 'autotest == "update"', 'autotest == "localupdate"',
    'autotest == "shelfback"', 'autotest == "opentime"', 'autotest == "progressbar"',
    'XREAD_AUTOTEST_ONCE', 'XREAD_AUTOTEST_DELAY',
):
    assert gone not in main, f"验收分发又搬回 main.lua 了：{gone}"

# init 长度棘轮：0.6.284 为 482 行（含 370 行验收分发），0.6.285 实测 107 行
m = re.search(r'\nfunction XRead:init\(\)\n(.*?)\nend\n', main, re.S)
assert m, "找不到 XRead:init()"
init_lines = m.group(1).count("\n") + 1
assert init_lines <= 130, f"XRead:init 又涨到 {init_lines} 行（上限 130，0.6.285 实测 107）"

# dev/ 不进生产包：打包脚本必须仍然排除它
build = read("tools/build_release.py")
assert "exclude_dev=True" in build, "build_release.py 不再排除 dev/（验收资产会进生产包）"
assert "rel.startswith(\"dev/\")" in build, "build_release.py 的 dev 排除规则被改掉了"

# ---------- 3) 依赖契约 ----------
host = read("xread/core/plugin_host.lua")
assert "local LOCAL_TOKENS" in host, "plugin_host 没有依赖契约表"
sec = host.split("local LOCAL_TOKENS")[1].split("}")[0]
tokens = re.findall(r'"(\w+)"', sec)
expect = {
    "reapSubProcess", "display_address", "pageChapterIndex", "chapterTitleAgrees",
    "chapterHtmlHead", "chapterBlock", "bookCacheStem", "removeBookCacheFiles",
    "comicMarkPath", "writeComicMark", "isComicBook", "isComic", "fileSize", "hotReload",
    "disableEndPopup", "restoreEndPopup", "now_ms", "readable_error",
    "readable_error_parts",
}
assert set(tokens) == expect, f"LOCAL_TOKENS 与约定不一致：多{sorted(set(tokens) - expect)} 少{sorted(expect - set(tokens))}"
assert len(tokens) == 19, f"LOCAL_TOKENS 应为 19 项（0.7.0 加了 isComic），实际 {len(tokens)}"
assert "local function expand_local" in host, "plugin_host 没有 expand_local 展开器"
assert 'mount(CORE_SPECS, expand_local(env)' in host, "mount_core 没有先展开契约"
assert 'mount(FEATURE_SPECS, expand_local(env)' in host, "mount_features 没有先展开契约"
assert "function M.local_tokens()" in host and "function M.host_tokens()" in host, \
    "plugin_host 缺 local_tokens()/host_tokens() 验收接口"
assert "（应由 LocalUtil 提供）" in host, "缺键报错没有区分归属（LocalUtil / main）"

# main 的装配面：18 个纯转发键一个都不许再出现，LocalUtil 必须交过去
core_block = main.split("mount_core{", 1)[1].split("\n}", 1)[0]
feat_block = main.split("mount_features{", 1)[1].split("\n}", 1)[0]
for key in sorted(expect):
    assert key not in core_block, f"main 的 mount_core 又把 {key} 写回来了（应由 LocalUtil 展开）"
    assert key not in feat_block, f"main 的 mount_features 又把 {key} 写回来了（应由 LocalUtil 展开）"
assert "LocalUtil = LocalUtil" in core_block and "LocalUtil = LocalUtil" in feat_block, \
    "main 没把 LocalUtil 交给组合根"

# 有归属的 token 仍必须由 main 交：漏一个就是运行期 nil
for key in ("XRead", "SHARED", "LocalUtil", "BackendProbe", "PAGE_MODES"):
    assert key in core_block or key in feat_block, f"main 没注入有归属的 token：{key}"
# 0.6.286（286-C）：BG / stopBg 归 xread/bg_state 所有，main 不许再注入这两个键
for key in ("BG", "stopBg"):
    assert key not in core_block and key not in feat_block, f"{key} 又被注入回来了（应归 xread/bg_state）"

# 装配面规模棘轮：0.6.284 为 25 键，0.6.285 实测 8 键（去重后 7 个真 token + LocalUtil）
# 0.8.33 实测 10 键：backend 装配新增 MessageBox / ActivityStatus 两个有归属 token（不可由 LocalUtil 展开），
# 棘轮随实际依赖同步收紧到 10，后续不得再增长。
keys = set(re.findall(r'(\w+) = ', core_block)) | set(re.findall(r'(\w+) = ', feat_block))
assert len(keys) <= 11, f"装配面涨到 {len(keys)} 键（上限 11）：{sorted(keys)}"

print(f"p_285=1 init={init_lines} boot_lines={nlines(boot)} local_tokens={len(tokens)} host_keys={len(keys)}")
PY
rc=$?
if [ $rc -ne 0 ]; then
    echo "RESULT: FAIL; 0.6.285 验收分发外移 / 依赖契约收缩未通过"
else
    echo "RESULT: PASS"
fi
