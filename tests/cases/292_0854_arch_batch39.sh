#!/bin/bash
# TC-292 0.8.54 架构第三十九批：
# ① 拆分 book/catalog_view.lua：章节行 ChapterRow 迁到 book/catalog_row.lua（setup 注入、零内部 require），并删除死组件 MiniButton 与未使用的 core/text_metrics.lua；
# ② 拆分 feature/feature_home.lua：静默排序与异步同步迁到 feature/home_sync.lua（setup 注入、零内部 require），父文件保留薄门面；
# ③ 抵消新增依赖边并清理未使用依赖：ui_kit 标题测量改本地 RenderText 实现（移除 TextWidget 补丁依赖）、home_view 内联刷新延迟（删除无引用的 uikit/config.lua），依赖边收紧到 673。
CASE_ID="292_0854_arch_batch39"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-292 0.8.54 架构第三十九批"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import glob, os, re, subprocess
from pathlib import Path
from xread_baseline import BASELINE, VERSION, VERSION_LINE

plugin = Path(os.environ["PLUGIN_SRC"])
root = plugin.parent
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

assert int(VERSION.split(".")[2]) >= 54 and VERSION_LINE in read("_meta"), f"版本基线不一致: {VERSION}"
for env_key, base_key in (
    ("XREAD_CATALOG_VIEW_LINES_MAX", "catalog_view_lines_max"),
    ("XREAD_CATALOG_ROW_LINES_MAX", "catalog_row_lines_max"),
    ("XREAD_FEATURE_HOME_LINES_MAX", "feature_home_lines_max"),
    ("XREAD_HOME_SYNC_LINES_MAX", "home_sync_lines_max"),
):
    assert int(os.environ[env_key]) == BASELINE[base_key], f"基线未导出/不一致: {base_key}"

# 1) 目录章节行拆分
cv = read("book/catalog_view")
cr = read("book/catalog_row")
cv_lines, cr_lines = len(cv.splitlines()), len(cr.splitlines())
assert cv_lines <= BASELINE["catalog_view_lines_max"], f"catalog_view 仍超限: {cv_lines}"
assert cr_lines <= BASELINE["catalog_row_lines_max"], f"catalog_row 仍超限: {cr_lines}"
assert "function M.setup(deps)" in cr and "function ChapterRow:colors()" in cr, "catalog_row 缺少 setup/colors"
for fn in ("function ChapterRow:rebuild()", "function ChapterRow:init()",
           "function ChapterRow:refreshCacheState(", "function ChapterRow:onTap(",
           "function ChapterRow:onFocus()", "function ChapterRow:onUnfocus()"):
    assert fn in cr, f"catalog_row 缺少 ChapterRow 方法: {fn}"
assert 'require("xread' not in cr, "catalog_row 不得直接 require xread 内部模块（应依赖注入）"
assert 'local ChapterRow = CatalogRow.ChapterRow' in cv, "catalog_view 未复用 catalog_row.ChapterRow"
assert 'local CatalogRow = require("xread.book.catalog_row")' in cv, "catalog_view 未装配 catalog_row"
assert 'CatalogRow.setup{ scaled = scaled, ChapterNo = ChapterNo, Repaint = Repaint }' in cv, "catalog_view 未向 catalog_row 注入依赖"
assert "UIManager:setDirty" not in cr and 'Repaint.setDirty(self, "ui")' in cr, "catalog_row 未走 Repaint 刷新"
assert "function ChapterRow:colors()" not in cv and "function ChapterRow:rebuild()" not in cv, "catalog_view 仍残留章节行实现"
assert "MiniButton" not in cv, "catalog_view 仍残留从未引用的 MiniButton"
assert "xread.core.text_metrics" not in cv and "xread.core.text_metrics" not in cr, "仍残留已删除的 text_metrics 引用"
assert not __import__("xread_contract").resolve_path("core/text_metrics", plugin).exists(), "未使用的 core/text_metrics.lua 未删除"

# 2) 首页同步拆分
fh = read("feature/feature_home")
hs = read("feature/home_sync")
fh_lines, hs_lines = len(fh.splitlines()), len(hs.splitlines())
assert fh_lines <= BASELINE["feature_home_lines_max"], f"feature_home 仍超限: {fh_lines}"
assert hs_lines <= BASELINE["home_sync_lines_max"], f"home_sync 仍超限: {hs_lines}"
assert "function M.setup(deps)" in hs, "home_sync 缺少 setup"
for fn in ("local function runSilentOrderSync(", "local function scheduleSilentOrderSync(",
           "local function syncRemoteOrder(", "local function loginAsync(",
           "local function fetchShelfAsync(", "local function syncProgressAsync(",
           "local function syncProgressFromHome("):
    assert fn in hs, f"home_sync 缺少迁移实现: {fn}"
assert 'require("xread' not in hs, "home_sync 不得直接 require xread 内部模块（应依赖注入）"
assert 'require("xread.feature.home_sync").setup{' in fh, "feature_home 未装配 home_sync"
assert "local function runSilentOrderSync(" not in fh and "local function syncProgressAsync(" not in fh, "feature_home 仍残留同步实现体"
assert "local function loginAsync(plugin, address, username, password, cb, opts)" in fh and "SHARED.hooks:register(\"loginAsync\", \"feature_home\", loginAsync)" in fh, "feature_home 未保留登录兼容门面"
assert "local function fetchShelfAsync(plugin, cb)" in fh and "SHARED.hooks:register(\"fetchShelfAsync\", \"feature_home\", fetchShelfAsync)" in fh, "feature_home 未保留拉书架兼容门面"
assert "SHARED.hooks:register(\"scheduleSilentOrderSync\", \"feature_home\", function(plugin, delay)" in fh, "feature_home 未保留静默排序门面"
assert "api.syncProgressFromHome = function(self, opts)" in fh, "feature_home 未保留首页同步门面"
assert 'local Screen = require("device").screen' not in fh, "feature_home 仍残留未使用的 Screen 依赖"

# 3) 抵消边与清理未使用依赖
uk = read("uikit/ui_kit")
hv = read("home/home_view")
assert 'local RenderText = require("ui/rendertext")' in uk and "local function text_width(text, face)" in uk, "ui_kit 未本地化标题测量"
assert "RenderText:sizeUtf8Text(0, Screen:getWidth(), face" in uk, "ui_kit 未直接调用 RenderText 测量"
assert 'require("ui/widget/textwidget")' not in uk and "getTextWidth" not in uk, "ui_kit 仍依赖 TextWidget 静态补丁"
assert "local CLEAN_REFRESH_DELAY, CLEAN_REFRESH_DELAY_LOW = 2.8, 5.0" in hv, "home_view 未内联刷新延迟常量"
assert 'require("xread.uikit.config")' not in hv, "home_view 仍残留 uikit.config 依赖"
assert not __import__("xread_contract").resolve_path("uikit/config", plugin).exists(), "未使用的 uikit/config.lua 未删除"
all_prod_src = "\n".join(p.read_text(encoding="utf-8") for p in
                         list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin)])
assert "xread.uikit.config" not in all_prod_src, "生产代码仍引用已删除的 uikit.config"
assert "xread.core.text_metrics" not in all_prod_src, "生产代码仍引用已删除的 text_metrics"

# 4) 生产体量、依赖边、服务数（单一基线口径）
prod = list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin), __import__("xread_contract").resolve_path("_meta", plugin)]
lines = sum(len(p.read_text(encoding="utf-8").splitlines()) for p in prod)
assert len(prod) == BASELINE["prod_files"], f"生产文件数异常: {len(prod)}"
assert lines <= BASELINE["prod_lines_baseline"] <= BASELINE["prod_lines_ceiling"], f"生产行数超基线: {lines}"
mods = {}
for f in glob.glob(str(plugin / "xread/**/*.lua"), recursive=True) + [str(__import__("xread_contract").resolve_path("main", plugin))]:
    rel = os.path.relpath(f, str(plugin)).replace(os.sep, "/")
    mods[rel] = "main" if rel == "main" else rel[:-4].replace("/", ".")
edges = set()
for rel, mod in mods.items():
    for dep in re.findall(r'require\("(xread[.][A-Za-z0-9_.]+)"\)', __import__("xread_contract").resolve_path(rel, plugin).read_text(encoding="utf-8")):
        if dep != mod:
            edges.add((mod, dep))
assert len(edges) <= BASELINE["dep_edges_max"], f"内部依赖边反弹: {len(edges)} > {BASELINE['dep_edges_max']}"
assert ("xread.book.catalog_view", "xread.book.catalog_row") in edges, "缺少目录拆分依赖边"
assert ("xread.feature.feature_home", "xread.feature.home_sync") in edges, "缺少首页同步拆分依赖边"
methods = sum(len(re.findall(r"function XRead:[A-Za-z_]", __import__("xread_contract").resolve_path(rel, plugin).read_text(encoding="utf-8"))) for rel in mods)
assert methods <= BASELINE["xread_methods_max"], f"XRead 方法数反弹: {methods}"
svc = set()
for p in prod:
    svc |= set(re.findall(r"SHARED\.services\.([a-z_]+)\s*=", p.read_text(encoding="utf-8")))
assert len(svc) >= BASELINE["services_min"], f"服务数不足: {len(svc)}"

# 5) Lua 语法
lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("book/catalog_view", "book/catalog_row",
            "feature/feature_home", "feature/home_sync",
            "uikit/ui_kit", "home/home_view", "main", "_meta"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, plugin)], capture_output=True, text=True)
    assert p.returncode == 0, f"语法错误 {rel}: {p.stderr}"
print(f"arch_batch39_0854=1 version={VERSION} files={len(prod)} lines={lines} catalog_view={cv_lines} catalog_row={cr_lines} feature_home={fh_lines} home_sync={hs_lines} edges={len(edges)} methods={methods} services={len(svc)}")
PY
[ "$?" -eq 0 ] || fail "0.8.54 架构第三十九批契约未通过"

case_finish