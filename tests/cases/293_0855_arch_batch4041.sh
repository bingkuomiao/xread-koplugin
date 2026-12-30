#!/bin/bash
# TC-293 0.8.55 架构第四十/四十一批（一次执行）：
# ① 拆分 uikit/reader_toolbar.lua：行构建 / 布局测量迁到 uikit/reader_toolbar_content.lua（setup 注入、零内部 require）；
# ② 拆分 home/home_view.lua：局部刷新 / 清理调度迁到 home/home_view_refresh.lua（setup 注入、零内部 require，保留 update 门面）；
# ③ 拆分 net/client.lua：认证、传输与请求封装迁到 net/client_http.lua（setup 注入、零内部 require，保持 net 不反向依赖）；
# ④ 抵消静态边并清理单消费者叶子：transient_guard / shelf_progress / swipe_gate 内联删除，总边 673→671。
CASE_ID="293_0855_arch_batch4041"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-293 0.8.55 架构第四十/四十一批"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import glob, os, re, subprocess
from pathlib import Path
from xread_baseline import BASELINE, VERSION, VERSION_LINE

plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

assert tuple(int(x) for x in VERSION.split(".")) >= (0, 8, 55) and VERSION_LINE in read("_meta"), f"版本基线不一致: {VERSION}"
for env_key, base_key in (
    ("XREAD_READER_TOOLBAR_LINES_MAX", "reader_toolbar_lines_max"),
    ("XREAD_READER_TOOLBAR_CONTENT_LINES_MAX", "reader_toolbar_content_lines_max"),
    ("XREAD_HOME_VIEW_LINES_MAX", "home_view_lines_max"),
    ("XREAD_HOME_VIEW_REFRESH_LINES_MAX", "home_view_refresh_lines_max"),
    ("XREAD_NET_CLIENT_LINES_MAX", "net_client_lines_max"),
    ("XREAD_NET_CLIENT_HTTP_LINES_MAX", "net_client_http_lines_max"),
):
    assert int(os.environ[env_key]) == BASELINE[base_key], f"基线未导出/不一致: {base_key}"

# 1) 正文工具栏拆分
rt = read("uikit/reader_toolbar")
rtc = read("uikit/reader_toolbar_content")
rt_lines, rtc_lines = len(rt.splitlines()), len(rtc.splitlines())
assert rt_lines <= BASELINE["reader_toolbar_lines_max"], f"reader_toolbar 仍超限: {rt_lines}"
assert rtc_lines <= BASELINE["reader_toolbar_content_lines_max"], f"reader_toolbar_content 超限: {rtc_lines}"
assert "function M.setup(deps)" in rtc and 'require("xread' not in rtc, "reader_toolbar_content 必须 setup 注入且零内部 require"
assert 'require("xread.uikit.reader_toolbar_content").setup{' in rt, "reader_toolbar 未装配 reader_toolbar_content"
assert "function Toolbar:_divider(" not in rt and "function Toolbar:_build_content(" not in rt, "reader_toolbar 仍残留行构建实现"
assert "function M._divider(self," in rtc and "function M._build_content(self)" in rtc, "reader_toolbar_content 缺少行构建方法"
assert "M.buildLightControl = LightControl.buildLightControl" not in rt, "reader_toolbar 仍保留亮度控件兼容导出"
assert "local function close_transient_modals(except)" in rt and 'require("xread.uikit.transient_guard")' not in rt, "transient_guard 未内联可追溯"

# 2) 首页刷新拆分
hv = read("home/home_view")
hvr = read("home/home_view_refresh")
hv_lines, hvr_lines = len(hv.splitlines()), len(hvr.splitlines())
assert hv_lines <= BASELINE["home_view_lines_max"], f"home_view 仍超限: {hv_lines}"
assert hvr_lines <= BASELINE["home_view_refresh_lines_max"], f"home_view_refresh 超限: {hvr_lines}"
assert "function M.setup(deps)" in hvr and 'require("xread' not in hvr, "home_view_refresh 必须 setup 注入且零内部 require"
assert 'require("xread.home.home_view_refresh").setup{' in hv, "home_view 未装配 home_view_refresh"
assert "function HomeWidget:updateHeader(" not in hv and "function HomeWidget:updateBook(" not in hv, "home_view 仍残留刷新实现"
assert "function M.updateHeader(self," in hvr and "function M.updateBook(self," in hvr, "home_view_refresh 缺少刷新方法"
assert "function HomeWidget:update(opts, refresh_kind, skip_section_clean)" in hv, "home_view 未保留 update 兼容门面"

# 3) 网络客户端分层拆分
cl = read("net/client")
ch = read("net/client_http")
cl_lines, ch_lines = len(cl.splitlines()), len(ch.splitlines())
assert cl_lines <= BASELINE["net_client_lines_max"], f"net/client 仍超限: {cl_lines}"
assert ch_lines <= BASELINE["net_client_http_lines_max"], f"net/client_http 超限: {ch_lines}"
assert "function M.setup(deps)" in ch and 'require("xread' not in ch, "client_http 必须 setup 注入且零内部 require"
assert 'require("xread.net.client_http").setup{' in cl, "client 未装配 client_http"
assert "function Client:login(" not in cl and "function Client:_rawPost(" not in cl and "function Client:_request(" not in cl, "client 仍残留传输实现"
assert "function methods.login(self," in ch and "function methods._rawPost(self," in ch and "function methods._request(self," in ch, "client_http 缺少认证/传输方法"
assert "local function clean_url(url)" in cl and "function Client:getBookInfo(" in cl, "client 未保留 clean_url 与业务 API 门面"

# 4) 叶子清理与依赖边收敛
for dead_rel in ("uikit/transient_guard", "uikit/shelf_progress", "core/swipe_gate"):
    assert not __import__("xread_contract").resolve_path(dead_rel, plugin).exists(), f"未删除单消费者叶子: {dead_rel}"
for token, needle in (("transient_guard", 'require("xread.uikit.transient_guard")'),
                      ("shelf_progress", 'require("xread.uikit.shelf_progress")'),
                      ("swipe_gate", 'require("xread.core.swipe_gate")')):
    for f in list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin)]:
        assert needle not in f.read_text(encoding="utf-8"), f"仍残留已删除模块引用 {token}: {f}"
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
for edge in (("xread.uikit.reader_toolbar", "xread.uikit.reader_toolbar_content"),
             ("xread.home.home_view", "xread.home.home_view_refresh"),
             ("xread.net.client", "xread.net.client_http")):
    assert edge in edges, f"缺少拆分依赖边: {edge}"
methods = sum(len(re.findall(r"function XRead:[A-Za-z_]", __import__("xread_contract").resolve_path(rel, plugin).read_text(encoding="utf-8"))) for rel in mods)
assert methods <= BASELINE["xread_methods_max"], f"XRead 方法数反弹: {methods}"

# 5) Lua 语法
lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("uikit/reader_toolbar", "uikit/reader_toolbar_content",
            "home/home_view", "home/home_view_refresh",
            "net/client", "net/client_http",
            "home/cards", "reader/reader_toolbar_ui",
            "main", "_meta"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, plugin)], capture_output=True, text=True)
    assert p.returncode == 0, f"语法错误 {rel}: {p.stderr}"
print(f"arch_batch4041_0855=1 version={VERSION} files={len(prod)} lines={lines} rt={rt_lines} rtc={rtc_lines} hv={hv_lines} hvr={hvr_lines} client={cl_lines} http={ch_lines} edges={len(edges)} methods={methods}")
PY
[ "$?" -eq 0 ] || fail "0.8.55 架构第四十/四十一批契约未通过"

case_finish