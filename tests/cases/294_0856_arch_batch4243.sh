#!/bin/bash
# TC-294 0.8.56 架构第四十一/四十二/四十三批（一次执行）：
# ① feature/cache/comic_open.lua → comic_open_prefetch.lua（预取队列/子进程预取）；
# ② home/layout.lua → layout_dashboard.lua（时钟/本地阅读仪表盘渲染装配）；
# ③ book/reading_stats.lua → reading_stats_data.lua（日志/SQLite/周统计聚合）；
# ④ menus/update.lua → update_about.lua（关于本机面板与后端版本读取）；
# ⑤ 抵消新增静态边：cover_index / reader_skin / cache_tick / card_text 单消费者叶子内联删除，边 671→667。
CASE_ID="294_0856_arch_batch4243"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-294 0.8.56 架构第四十一/四十二/四十三批"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
from xread_baseline import BASELINE, VERSION, VERSION_LINE

plugin = Path(os.environ["PLUGIN_SRC"])
root = plugin.parent
def read(rel): return (plugin / rel).read_text(encoding="utf-8")

assert tuple(int(x) for x in VERSION.split(".")) >= (0, 8, 56) and VERSION_LINE in read("_meta.lua"), f"版本基线不一致: {VERSION}"
for env_key, base_key in (
    ("XREAD_COMIC_OPEN_LINES_MAX", "comic_open_lines_max"),
    ("XREAD_COMIC_OPEN_PREFETCH_LINES_MAX", "comic_open_prefetch_lines_max"),
    ("XREAD_HOME_LAYOUT_LINES_MAX", "home_layout_lines_max"),
    ("XREAD_LAYOUT_DASHBOARD_LINES_MAX", "layout_dashboard_lines_max"),
    ("XREAD_READING_STATS_LINES_MAX", "reading_stats_lines_max"),
    ("XREAD_READING_STATS_DATA_LINES_MAX", "reading_stats_data_lines_max"),
    ("XREAD_MENU_UPDATE_LINES_MAX", "menu_update_lines_max"),
    ("XREAD_UPDATE_ABOUT_LINES_MAX", "update_about_lines_max"),
):
    assert int(os.environ[env_key]) == BASELINE[base_key], f"基线未导出/不一致: {base_key}"

# 1) comic_open 拆分
co = read("xread/feature/cache/comic_open.lua")
cop = read("xread/feature/cache/comic_open_prefetch.lua")
co_lines, cop_lines = len(co.splitlines()), len(cop.splitlines())
assert co_lines <= BASELINE["comic_open_lines_max"] == 600, f"comic_open 仍超限: {co_lines}"
assert cop_lines <= BASELINE["comic_open_prefetch_lines_max"] == 350, f"comic_open_prefetch 超限: {cop_lines}"
assert "function M.setup(deps)" in cop and 'require("xread' not in cop, "comic_open_prefetch 必须 setup 注入且零内部 require"
assert 'require("xread.feature.cache.comic_open_prefetch").setup' in co, "comic_open 未装配 comic_open_prefetch"
assert "Prefetch.install(XRead, SHARED, api)" in co, "comic_open 未安装预取队列模块"
assert "function api.prefetchChapters(self, book, chapters, from_index, count)" not in co, "comic_open 仍残留预取实现"
assert "function api.prefetchChapters(self, book, chapters, from_index, count)" in cop, "comic_open_prefetch 缺少预取实现"
assert "function methods.trimQueue(SHARED, job, ahead, anchor, ranges)" in cop, "comic_open_prefetch 缺少 trimQueue 导出"
assert "SHARED.cancelComicPrefetch = cancelComicPrefetch" in cop, "comic_open_prefetch 未挂载取消预取服务"

# 2) home/layout 拆分
lay = read("xread/home/layout.lua")
dash = read("xread/home/layout_dashboard.lua")
lay_lines, dash_lines = len(lay.splitlines()), len(dash.splitlines())
assert lay_lines <= BASELINE["home_layout_lines_max"] == 600, f"home/layout 仍超限: {lay_lines}"
assert dash_lines <= BASELINE["layout_dashboard_lines_max"] == 300, f"layout_dashboard 超限: {dash_lines}"
assert "function M.setup(deps)" in dash and 'require("xread' not in dash, "layout_dashboard 必须 setup 注入且零内部 require"
assert 'require("xread.home.layout_dashboard").setup' in lay, "home/layout 未装配 layout_dashboard"
assert "local function dashboard_stats_card(" not in lay and "local function dashboard_clock_card(" not in lay, "home/layout 仍残留仪表盘实现"
assert "local function dashboard_stats_card(" in dash and "local function dashboard_clock_card(" in dash, "layout_dashboard 缺少仪表盘卡片实现"
assert "function methods.build_dashboard(self, children, x, y, w, h, gap, clock_min, clock_ratio, gap_factor)" in dash, "layout_dashboard 缺少 build_dashboard"
assert "function M._build_dashboard(self, children, x, y, w, h, gap, clock_min, clock_ratio, gap_factor) return Dashboard.build_dashboard(" in lay, "home/layout 缺少 _build_dashboard 兼容门面"

# 3) book/reading_stats 拆分
rs = read("xread/book/reading_stats.lua")
rsd = read("xread/book/reading_stats_data.lua")
rs_lines, rsd_lines = len(rs.splitlines()), len(rsd.splitlines())
assert rs_lines <= BASELINE["reading_stats_lines_max"] == 580, f"reading_stats 仍超限: {rs_lines}"
assert rsd_lines <= BASELINE["reading_stats_data_lines_max"] == 350, f"reading_stats_data 超限: {rsd_lines}"
assert "function M.setup(deps)" in rsd and 'require("xread' not in rsd, "reading_stats_data 必须 setup 注入且零内部 require"
assert 'require("xread.book.reading_stats_data").setup' in rs, "reading_stats 未装配 reading_stats_data"
assert "local function stemName(" not in rs and "function methods.loadData()" not in rs, "reading_stats 仍残留统计聚合实现"
assert "function methods.record(book_name, seconds)" in rsd and "function methods.loadData()" in rsd, "reading_stats_data 缺少记录/数据聚合"
assert "function methods.getHomeStats()" in rsd and "function methods.bucketize(days, tab)" in rsd, "reading_stats_data 缺少周统计聚合"
assert "function ReadingStats.record(book_name, seconds) return StatsData.record(book_name, seconds) end" in rs, "reading_stats 缺少 record 兼容门面"
assert "function ReadingStats.getHomeStats() return StatsData.getHomeStats() end" in rs, "reading_stats 缺少 getHomeStats 兼容门面"

# 4) menus/update 拆分
up = read("xread/menus/update.lua")
about = read("xread/menus/update_about.lua")
up_lines, about_lines = len(up.splitlines()), len(about.splitlines())
assert up_lines <= BASELINE["menu_update_lines_max"] == 600, f"menus/update 仍超限: {up_lines}"
assert about_lines <= BASELINE["update_about_lines_max"] == 300, f"update_about 超限: {about_lines}"
assert "function M.setup(deps)" in about and 'require("xread' not in about, "update_about 必须 setup 注入且零内部 require"
assert 'require("xread.menus.update_about").setup' in up, "update 未装配 update_about"
assert "UpdateAbout.install(env, api)" in up, "update 未调用 UpdateAbout.install"
assert "function checkUpdateBest(updater) return UpdateAbout.checkUpdateBest(updater) end" in up, "update 缺少 checkUpdateBest 兼容门面"
assert "function api.showAboutPanel(self, edge_panel)" not in up and "function api._showAboutPanel(self)" not in up, "update.lua 仍残留关于本机实现"
assert "function api.showAboutPanel(self, edge_panel)" in about and "function api._showAboutPanel(self)" in about, "update_about 缺少关于本机实现"
assert "methods.checkUpdateBest = checkUpdateBest" in about, "update_about 未导出 checkUpdateBest"
assert "error(tostring(rinfo or rmanifest), 0)" in about, "update_about 丢失检查更新失败原文"
assert "UpdateJobs.runUpdateCheckAsync(self, on_result, 25, SHARED, checkUpdateBest)" in up, "update 升级检查异步编排被破坏"
assert "function api.confirmUpdate" in up and "function api.applyUpdateFlow" in up, "update 升级安装关键链路被破坏"

# 5) 单消费者叶子内联删除与抵消静态边
for dead_rel in ("xread/cache/cover_index.lua", "xread/uikit/reader_skin.lua", "xread/core/cache_tick.lua", "xread/uikit/card_text.lua"):
    assert not (plugin / dead_rel).exists(), f"未删除单消费者叶子: {dead_rel}"
cc = read("xread/cache/cover_cache.lua")
assert "local CoverIndex = {}" in cc and 'require("xread.cache.cover_index")' not in cc, "cover_index 未内联进 cover_cache"
rt = read("xread/uikit/reader_toolbar.lua")
assert "local Skin = {}" in rt and 'require("xread.uikit.reader_skin")' not in rt, "reader_skin 未内联进 reader_toolbar"
cs = read("xread/core/cache_states.lua")
assert "function M.interval(idle)" in cs and "function M.should_stop(idle)" in cs, "cache_tick 策略未并入 cache_states"
cv = read("xread/book/catalog_view.lua")
assert "= CacheStates" in cv and "local CacheTick" in cv and 'require("xread.core.cache_tick")' not in cv, "catalog_view 未改用 cache_states"
dc = read("xread/uikit/dialog_card.lua")
assert "local CardText = {}" in dc and "function CardText.wrapText(" in dc and 'require("xread.uikit.card_text")' not in dc, "card_text 未内联进 dialog_card"

# 6) 基线与语法
assert BASELINE["prod_lines_baseline"] == 39967 and BASELINE["prod_lines_ceiling"] == 40000, "生产行数基线异常"
assert BASELINE["dep_edges_max"] == 667, "依赖边上限未收紧到 667"
prod = list((plugin / "xread").rglob("*.lua")) + [plugin / "main.lua", plugin / "_meta.lua"]
lines = sum(len(p.read_text(encoding="utf-8").splitlines()) for p in prod)
assert len(prod) == BASELINE["prod_files"] and lines == BASELINE["prod_lines_baseline"], f"生产代码统计异常: {len(prod)} 文件 / {lines} 行"
lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/feature/cache/comic_open.lua", "xread/feature/cache/comic_open_prefetch.lua",
            "xread/home/layout.lua", "xread/home/layout_dashboard.lua",
            "xread/book/reading_stats.lua", "xread/book/reading_stats_data.lua",
            "xread/menus/update.lua", "xread/menus/update_about.lua",
            "xread/cache/cover_cache.lua", "xread/uikit/reader_toolbar.lua",
            "xread/core/cache_states.lua", "xread/book/catalog_view.lua",
            "xread/uikit/dialog_card.lua", "_meta.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (plugin / rel)], capture_output=True, text=True)
    assert p.returncode == 0, f"语法错误 {rel}: {p.stderr}"
print(f"arch_batch4243_0856=1 files={len(prod)} lines={lines} edges<=667")
PY
[ "$?" -eq 0 ] || fail "0.8.56 架构契约未通过"

case_finish