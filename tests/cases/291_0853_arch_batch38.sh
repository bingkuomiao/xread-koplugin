#!/bin/bash
# TC-291 0.8.53 架构第三十八批（P1×2）：
# ① 拆分 uikit/reader_toolbar.lua：亮度滑条/控件构造迁到 uikit/reader_light_control.lua（setup 注入、零内部 require）；
# ② 拆分 home/cards.lua：Hero 卡片构建器迁到 home/cards_hero.lua（setup 注入、零内部 require）。
CASE_ID="291_0853_arch_batch38"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-291 0.8.53 架构第三十八批"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import glob, os, re, subprocess
from pathlib import Path
from xread_baseline import BASELINE, VERSION, VERSION_LINE

plugin = Path(os.environ["PLUGIN_SRC"])
root = plugin.parent
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

assert VERSION_LINE in read("_meta"), f"版本基线不一致: {VERSION}"
assert int(os.environ["XREAD_READER_TOOLBAR_LINES_MAX"]) == BASELINE["reader_toolbar_lines_max"]
assert int(os.environ["XREAD_CARDS_LINES_MAX"]) == BASELINE["cards_lines_max"]

# 1) 亮度控件拆分
rt = read("uikit/reader_toolbar")
lc = read("uikit/reader_light_control")
rt_lines, lc_lines = len(rt.splitlines()), len(lc.splitlines())
assert rt_lines <= BASELINE["reader_toolbar_lines_max"], f"reader_toolbar 仍超限: {rt_lines}"
assert "function M.setup(deps)" in lc and "function M.buildLightControl(opts)" in lc, "reader_light_control 缺少 setup/buildLightControl"
assert "local SliderBar = InputContainer:extend{" in lc, "reader_light_control 缺少 SliderBar"
assert 'require("xread' not in lc, "reader_light_control 不得直接 require xread 内部模块（应依赖注入）"
assert 'require("xread.uikit.reader_light_control")' in rt and "LightControlModule.setup{" in read("uikit/reader_toolbar_content"), "reader_toolbar 未装配 reader_light_control"
assert "M.buildLightControl = LightControl.buildLightControl" not in rt, "reader_toolbar 仍保留亮度控件兼容导出"
assert "LightControl.buildLightControl" in read("menus/boot_manage"), "boot_manage 未直接调用亮度控件"
assert "local circle_icon_button, SliderBar = LightControl.circle_icon_button, LightControl.SliderBar" in read("uikit/reader_toolbar_content"), "reader_toolbar 未复用注入的滑条/圆钮"
assert 'function M.buildLightControl(opts)' not in rt, "reader_toolbar 仍残留亮度控件函数体"
assert 'UIManager:setDirty(' not in lc and 'Repaint.setDirty(self.owner' in lc, "亮度滑条刷新未走 Repaint"

# 2) Hero 卡片拆分
cards = read("home/cards")
hero = read("home/cards_hero")
cards_lines, hero_lines = len(cards.splitlines()), len(hero.splitlines())
assert cards_lines <= BASELINE["cards_lines_max"], f"cards 仍超限: {cards_lines}"
assert "function M.setup(deps)" in hero and "local function hero_card(" in hero and "local function hero_card_classic(" in hero, "cards_hero 缺少 setup/Hero 构建器"
assert 'require("xread' not in hero, "cards_hero 不得直接 require xread 内部模块（应依赖注入）"
assert 'require("xread.home.cards_hero").setup{' in cards, "cards 未装配 cards_hero"
assert "hero_card = CardsHero.hero_card" in cards and "hero_card_classic = CardsHero.hero_card_classic" in cards, "cards 未保留 Hero 兼容导出"
assert "local function hero_card(" not in cards and "local function hero_card_classic(" not in cards, "cards 仍残留 Hero 函数体"
assert 'local Device = require("device")' not in cards, "cards 仍残留已随 Hero 迁出的 Device 依赖"
assert 'local Config = require("xread.uikit.config")' not in read("home/layout"), "layout 仍残留未使用的 Config 依赖"
assert 'local Tokens = require("xread.uikit.tokens")' not in read("uikit/header_spec"), "header_spec 仍残留 Tokens 依赖"

# 3) 生产体量、依赖边、服务数（单一基线口径）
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
assert len(edges) <= BASELINE["dep_edges_max"], f"依赖边上涨: {len(edges)}"
methods = sum(len(re.findall(r"function XRead:[A-Za-z_]", __import__("xread_contract").resolve_path(rel, plugin).read_text(encoding="utf-8"))) for rel in mods)
assert methods <= BASELINE["xread_methods_max"], f"XRead 方法数反弹: {methods}"
svc = set()
for p in prod:
    svc |= set(re.findall(r"SHARED\.services\.([a-z_]+)\s*=", p.read_text(encoding="utf-8")))
assert len(svc) >= BASELINE["services_min"], f"服务数不足: {len(svc)}"

# 4) Lua 语法
lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("uikit/reader_toolbar", "uikit/reader_light_control",
            "home/cards", "home/cards_hero",
            "home/layout", "uikit/header_spec"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, plugin)], capture_output=True, text=True)
    assert p.returncode == 0, f"语法错误 {rel}: {p.stderr}"
print(f"arch_batch38_0853=1 version={VERSION} files={len(prod)} lines={lines} reader_toolbar={rt_lines} light={lc_lines} cards={cards_lines} cards_hero={hero_lines} edges={len(edges)} methods={methods} services={len(svc)}")
PY
[ "$?" -eq 0 ] || fail "0.8.53 架构第三十八批契约未通过"

case_finish