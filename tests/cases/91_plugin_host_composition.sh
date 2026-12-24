#!/bin/bash
# TC-91 0.6.217 组合根与 main 拆分护栏（静态，秒级）
# 目标：P0 批次 1 —— plugin_host 成为核心基础设施唯一装配入口；
#       main.lua 从 4,089 行降到 ≤3,200；抽出代码不反向引用 main 私有 local。
CASE_ID="91_plugin_host_composition"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-91 组合根与 main 拆分"

python3 - "$PLUGIN_SRC" <<'PY'
import re, sys
from pathlib import Path

root = Path(sys.argv[1])
main = (__import__("xread_contract").resolve_path("main", root)).read_text(encoding='utf-8')
host = (__import__("xread_contract").resolve_path("core/plugin_host", root)).read_text(encoding='utf-8')
util = (__import__("xread_contract").resolve_path("core/local_util", root)).read_text(encoding='utf-8')
feedback = (__import__("xread_contract").resolve_path("panels/feedback", root)).read_text(encoding='utf-8')
shelf = (__import__("xread_contract").resolve_path("book/bookshelf_view", root)).read_text(encoding='utf-8')
meta = (__import__("xread_contract").resolve_path("_meta", root)).read_text(encoding='utf-8')

def check(cond, msg):
    if not cond:
        print('FAIL: ' + msg)
        sys.exit(1)

lines = main.count('\n') + 1
# 0.6.227-229 的漫画落点/页脚/翻页守卫让 main.lua 从 3186 涨到 3292；
# 0.6.231 只收紧硬上限到 3000，_openHtmlSeamless（约 330 行）的拆出排到 0.6.232。
# 0.6.285：验收分发（370 行）外移 + 依赖契约收缩后实测 2525，上限从 2900 收紧到 2550
check(lines <= 2550, f'main.lua 仍为 {lines} 行（上限 ≤2550，0.6.285 收紧）')
check('require("xread.core.plugin_host").mount_core{' in main, 'main 未通过 plugin_host 装配核心模块')
for mod in ('settings_log', 'backend', 'more_panel', 'cover_pipeline', 'reader_toolbar_ui'):
    check(f'require("xread.{mod}").install' not in main, f'main 仍直接 install {mod}')
check('function M.install' not in host, 'plugin_host 自己不应再定义 install')
check(host.count('name = "') >= 5, 'plugin_host 核心 spec 少于 5 个')
check('function M.core_modules()' in host, 'plugin_host 缺少 core_modules() 验收接口')
# 0.6.239（P0）：feature 装配也归 host，main 里不得再有 feature 的 require(...).install
check(main.count('.install{') == 0, f'main 仍有 {main.count(".install{")} 处 .install{{ 装配点（0.6.242 起应为 0）')
check('mount_features{' in main, 'main 未通过 plugin_host 装配 feature')
feat_names = re.findall(r'name = "feature_(\w+)"', host)
check(len(feat_names) >= 6, f'plugin_host feature spec 只有 {len(feat_names)} 个（应 ≥6）')
check('function M.feature_modules()' in host, 'plugin_host 缺少 feature_modules() 验收接口')
# 0.6.241：feature 模块同样改为 setup(env)，由 host 以 "setup" 动词装配
# 0.6.285：装配前先 expand_local（依赖契约展开），断言改成「FEATURE_SPECS 仍以 setup 动词装配」
check(re.search(r'mount\(FEATURE_SPECS, \w+\(?env\)?, "features", "setup"\)', host),
      'host 未以 setup 装配 feature')
for _fn in ('home', 'font', 'quick_actions', 'menus', 'book_settings', 'book_cache'):
    # 0.7.0：feature_* 进了 xread/feature/
    _mod = (root / f'xread/feature/feature_{_fn}.lua').read_text(encoding='utf-8')
    check('function M.setup(env)' in _mod, f'feature_{_fn} 未改为 setup(env)')
    check('function M.install(' not in _mod, f'feature_{_fn} 仍定义 M.install')
# 0.6.240：菜单层七个规格组合装进 xread/menus.lua，feature_menus 只做委托
menus_init = (__import__("xread_contract").resolve_path("menus", root)).read_text(encoding='utf-8')
check('function M.setup' in menus_init, 'menus.lua 缺少合装 setup')
for _mn in ('more', 'update', 'test', 'server', 'account', 'cache', 'settings'):
    check(f'"xread.menus.{_mn}"' in menus_init, f'menus 未覆盖 {_mn}')
feat_menus = (__import__("xread_contract").resolve_path("feature/feature_menus", root)).read_text(encoding='utf-8')
check('require("xread.menus").setup(env)' in feat_menus, 'feature_menus 未委托 menus 合装层')
for _mn in ('more', 'update', 'test', 'server', 'account', 'cache', 'settings'):
    check(f'require("xread.menus.{_mn}")' not in feat_menus, f'feature_menus 仍直装子组 {_mn}')
for fn in feat_names:
    check(f'require("xread.feature_{fn}").install' not in main, f'main 仍直接 install feature_{fn}')

# 每个 feature spec 的 deps 键都必须出现在 main 的 mount_features{...} 实参里，
# 防止「spec 少写一个键 → 运行期拿到 nil」这类静默事故。
mount_block = main.split('mount_features{', 1)[1].split('\n}', 1)[0]
feat_sec = host.split('local FEATURE_SPECS')[1].split('local function mount')[0]
spec_deps = re.findall(r'deps = \{([^}]*)\}', feat_sec)
# 0.6.285：由 LocalUtil 派生的纯转发键不再由 main 注入，改由 host 的 LOCAL_TOKENS 展开；
# 只要求「不在实参里的键」必须在 LOCAL_TOKENS 里登记过（未登记的仍然算缺键）。
local_sec = host.split('local LOCAL_TOKENS')[1].split('}')[0]
local_tokens = set(re.findall(r'"(\w+)"', local_sec))
missing = []
for chunk in spec_deps:
    for key in re.findall(r'"(\w+)"', chunk):
        if key not in mount_block and key not in local_tokens:
            missing.append(key)
check(not missing, 'mount_features 缺键: ' + ','.join(sorted(set(missing))))


check('local function reapSubProcess' not in main, 'reapSubProcess 仍在 main')
check('local function readPluginVersion' not in main, 'readPluginVersion 仍在 main')
check('function XRead:showInfo' not in main, 'showInfo 仍在 main')
check('function XRead:openShelf' not in main, 'openShelf 仍在 main')
check('require("xread.panels.feedback").attach(XRead' in main, 'main 未接入 feedback 门面')
check(main.index('feedback").attach') < main.index('function XRead:init()'), 'feedback 必须在 init 之前装配')

for name in ('reapSubProcess', 'readPluginVersion', 'pageChapterIndex', 'chapterBlock',
             'bookCacheStem', 'isComicBook', 'hotReload', 'readable_error', 'moveItemAfter',
             'xreadTocEntries', 'looksLikeComic'):
    check(f'M.{name} = {name}' in util, f'local_util 未导出 {name}')
check('xread[/\\\\]core[/\\\\]' in util, 'readPluginVersion 未按 xread/core 上两级定位插件根')
check('function api.spawnNetTask(self, fn, on_done)' in feedback, 'feedback 未接住后台网络任务')
check('function api.scheduleNetJob(self, delay, job, max_wait)' in feedback, 'feedback 未接住网络调度')
check('function api.openShelf(self)' in shelf, 'openShelf 未迁入 bookshelf_view 的 shelf 服务')
check('function api._refreshShelfInBackground(self)' in shelf, '书架后台刷新未迁入 bookshelf_view 的 shelf 服务')
vm = re.search(r'version\s*=\s*"([0-9.]+)"', meta)
check(vm and tuple(int(x) for x in vm.group(1).split('.')) >= (0, 6, 218), '版本早于 0.6.218')

# 0.6.242：装配动词全量收敛到 setup，install 只允许出现在非装配语义处（0 处）
check(re.search(r'mount\(CORE_SPECS, \w+\(?env\)?, "core", "setup"\)', host),
      'host 未以 setup 装配 core')
check('function M.set_mode(next_mode)' in (__import__("xread_contract").resolve_path("uikit/engine_progress", root)).read_text(encoding='utf-8'),
      'engine_progress 未把运行时模式设置器改名为 set_mode')
prod_install = []
for _p in list((root / 'xread').rglob('*.lua')) + [__import__("xread_contract").resolve_path("main", root)]:
    if 'dev' in _p.parts:
        continue
    _t = _p.read_text(encoding='utf-8')
    if re.search(r'function M\.install\(', _t):
        prod_install.append(str(_p.relative_to(root)))
check(not prod_install, '仍有模块定义 M.install: ' + ','.join(prod_install))
# 0.7.0：模块按层归位，这里用 (层, 模块名) 显式定位，不再拼 xread/{name}.lua
for _layer, _cm in (('core', 'settings_log'), ('net', 'backend'), ('panels', 'more_panel'),
                    ('cache', 'cover_pipeline'), ('reader', 'reader_toolbar_ui')):
    _t = (root / f'xread/{_layer}/{_cm}.lua').read_text(encoding='utf-8')
    check('function M.setup(env)' in _t, f'{_cm} 未改为 setup(env)')
for _layer, _sm in (('book', 'bookshelf_view'), ('home', 'home_screen'),
                    ('home', 'home_ticker'), ('panels', 'book_settings_panel')):
    _t = (root / f'xread/{_layer}/{_sm}.lua').read_text(encoding='utf-8')
    check('function M.setup(env)' in _t, f'{_sm} 未改为 setup(env)')
_t = (__import__("xread_contract").resolve_path("home/home_screen", root)).read_text(encoding='utf-8')
check('function M.setup(' in _t, 'home_screen 缺 setup')
print(f'PASS: main={lines} core_specs=5 feature_specs={len(feat_names)} deps_ok=1 moved=9')
PY
rc=$?
if [ "$rc" -ne 0 ]; then
    fail "组合根/main 拆分断言失败（rc=$rc）"
else
    log "  组合根与 main 拆分断言通过"
fi

case_finish
