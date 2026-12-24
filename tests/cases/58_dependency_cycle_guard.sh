#!/bin/bash
# TC-58 0.6.243 依赖环与纯数值叶子（静态）
# 背景：全仓唯一一对双向依赖是 miui/ui_kit ↔ ui/layout ——
#      ui_kit.clamp 要 layout 的实现，layout.scaled 要 ui_kit 的实现，两边靠惰性 require 硬撑。
# 验收：
#   1) xread/core/metrics.lua 为纯数值叶子（不 require 任何 xread 模块），clamp 唯一实现在此；
#   2) ui_kit 不再引用 xread.uikit.layout（只委托 metrics）；
#   3) ui_scale / util 的 clamp 也指向叶子，不再绕 layout；
#   4) 静态 require 图的双向依赖对数 == 0；
#   5) 依赖边数不超过 683（棘轮，0.8.21 前光能力并入 core/activity_status：删除 menus/frontlight（−1）、menus/update 改依赖 activity_status（±0）、reader_toolbar_ui 复用已依赖的 activity_status（±0），实测 683，只降不涨；0.8.13 架构收敛第九批：6 个通用 UI 基础模块迁入 uikit、删除死模块 menus/json、wall_clock 并入 core/timer，实测 684）；
#   6) XRead: 方法数不超过 180（棘轮，0.8.4 第八批再下沉 traceStart/_traceLine 后实测 180，只降不涨）。
CASE_ID="58_dependency_cycle_guard"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-58 依赖环与纯数值叶子"

python3 - "$PLUGIN_SRC" <<'PY'
import re, sys, glob, os
from pathlib import Path
from xread_baseline import BASELINE

root = Path(sys.argv[1])

def check(cond, msg):
    if not cond:
        print('FAIL: ' + msg)
        sys.exit(1)

def read(rel): return __import__("xread_contract").read_text(rel, root)

metrics = read('core/metrics')
# 0.8.4：clamp 叶子下沉到 core.metrics，切断 uikit->ui 两条跨层依赖；且该叶子仍零依赖、不碰 device/ui。
check('function M.clamp(v, a, b)' in metrics, 'metrics 未定义 clamp')
check('require("xread' not in metrics, 'metrics 不是叶子：仍 require xread 模块')
check('require("device' not in metrics and 'require("ui/' not in metrics,
      'metrics 不是纯函数层：引用了 device/ui')

layout = read('uikit/layout')
check('require("xread.core.metrics")' in layout, 'layout 未接 core.metrics')
check('M.clamp = Metrics.clamp' in layout, 'layout.clamp 未委托 metrics')
check('function M.clamp(v, a, b)' not in layout, 'layout 仍自己实现 clamp（应只委托）')

ukit = read('uikit/ui_kit')
check('"xread.uikit.layout"' not in ukit, 'ui_kit 仍引用 layout（双向依赖未解）')
check('M.clamp' not in ukit, 'ui_kit 又出现 clamp 入口（0.6.277 已删，唯一实现留在 metrics）')

for rel, pat in (('uikit/ui_scale', 'require("xread.core.metrics").clamp'),
                 ('uikit/util', 'require("xread.core.metrics").clamp')):
    t = read(rel)
    check(pat in t, f'{rel} 的 clamp 未指向 metrics')
    check('require("xread.uikit.layout").clamp' not in t, f'{rel} 仍绕 layout 取 clamp')

# 静态 require 图
mods = {}
for f in glob.glob(str(root / 'xread/**/*.lua'), recursive=True) + [str(__import__("xread_contract").resolve_path("main", root))]:
    rel = os.path.relpath(f, str(root)).replace(os.sep, '/')
    if rel == 'main':
        mods[rel] = 'main'
    elif rel.endswith('.lua'):
        mods[rel] = rel[:-4].replace('/', '.')
files = {v: k for k, v in mods.items()}
edges = set()
for rel, mod in mods.items():
    t = __import__("xread_contract").resolve_path(rel, root).read_text(encoding='utf-8')
    for dep in re.findall(r'require\("(xread[.][A-Za-z0-9_.]+)"\)', t):
        if dep != mod:
            edges.add((mod, dep))
missing = sorted({d for _, d in edges if d not in files})
check(not missing, '存在解析不到的 xread 依赖: ' + ','.join(missing))
pairs = sorted({tuple(sorted((a, b))) for a, b in edges if (b, a) in edges})
check(not pairs, '仍有双向依赖: ' + ','.join('%s<->%s' % p for p in pairs))
check(len(edges) <= BASELINE["dep_edges_max"], f'内部依赖边 {len(edges)} 超过棘轮 674（0.8.47 架构收敛第三十四批：main 去掉 Plog/HeroInfo 等已迁出依赖、net/backend 新增 Plog/now_ms 注入并移除 main 直接依赖后净减 1 条，实测 674，只许降不许涨；0.8.33 架构收敛第十六批：页脚/落点/后台缓存 12 个方法迁入 SHARED.services，未新增 require 边，实测 675，只许降不许涨；0.8.26 架构收敛第十五批：统一 SHARED.services 服务命名空间、Plog 去 host 兜底、17 个跨层方法服务化后边数保持 675，只降不涨；0.8.25 架构收敛第十四批：日志/书内设置服务化后移除 reading_ops 未使用的 quick.turn 依赖，实测 675，只降不涨；0.8.24 架构收敛第十三批：清理 progress_toast 未使用的 uikit.repaint require，实测 676，只降不涨；0.8.21 架构收敛第十二批：quick→book 清零，BookExport/ReadingStats 由组合根经 Ctx 注入（删 4 条 quick→book require、reader_page 改 core.chapter_no、main 新增 require reading_stats +1），净 −3，实测 677，只降不涨；0.8.21 架构收敛第十一批：menus→net 清零（update/update_wallpaper 改由组合根注入 Net/AsyncHttp，3→2 净 −1）；quick/close 改用 self._home_view:raise_window() 去掉对 home.home_view 的依赖（−1）；comic_read_index 由 core 迁入 data、book_settings_panel 由 book 迁入 panels，层语义归位、边数不变，实测 680，只降不涨；0.8.21 架构收敛第十批：update 去掉对 home.home_view 的 require 改查 self._home_view（−1），home_screen 的 WifiInfo 改由主装配经 Ctx 注入（home→panels −1、main→panels +1），净 −1 实测 682，只降不涨；0.8.21 前光能力并入 core/activity_status：删除 menus/frontlight（−1）、menus/update 改依赖 activity_status（±0）、reader_toolbar_ui 复用已依赖的 activity_status（±0），实测 683，只降不涨；0.8.13 架构收敛第九批：panels 下 layout/ui_common/overlay/dialog_card/card_text/card_autotest 六个通用 UI 基础模块迁入 uikit（uikit→panels 反向边清零、panels→uikit 17→19）；删除无引用死模块 menus/json（−1）；wall_clock 并入 core/timer 并清理已 require timer 文件的重复依赖（691→684 净 −7，只许降不许涨）；0.8.3 架构收敛第六批：cache.cover_cache 请求函数注入去掉 cache→net，reader_toolbar_ui 改用 core.chapter_no 去掉 reader→book 并由组合根注入 BackendProbe 去掉 reader→net；新增 reader→core.chapter_no 1 条，净 690→688，只许降不许涨；0.8.3 架构收敛第四/五批：核心层动态反向依赖清零、book_filter 下沉 data、diag 上传传输注入、quick_panel→reader、chapter_state→cache、engine_progress→uikit，依赖边仍 690，只许降不许涨；0.8.3 架构收敛第三批：首页 home_view/hero_info/gesture_bridge 从 uikit 迁入 home 业务层，hero_info 的本地 guard 改走 core.err，去掉 quick.common 依赖；uikit 仅允许依赖 core/ui/uikit，实测 690，只许降不许涨；0.8.2 架构收敛第二批：net.backend 的 Repaint/ProgressToast 与 cache.cover_pipeline 的 Layout 改为组合根注入，ui_primitives 的时钟改走 ffiutil，基础设施层反向 UI 依赖清零，691；0.7.108 目录底栏复用书架同款 Pager.footer 新增 catalog_view→uikit.pager +1 → 697，未引入双向依赖，只许降不许涨；0.7.98 实测存量 696：PIN 锁屏新增 10 条依赖边（core/pinlock→ui/pinlock_screen/core/timer/core/shared/menus 等）+ 正文工具栏未知态改异步探活 +1（reader_toolbar_ui→net/backend_probe），未引入双向依赖，只许降不许涨；0.7.91 实测存量 685；本轮休眠管理迁移与状态栏隐藏未新增内部 require 边，按 685 封顶，只许降不许涨；0.7.62 运行产物统一到 <data>/xread/ +5 → 665：5 个模块（reading_stats / chapter_cache / meta_cache / updater / reader_page）各新增一条 →core.paths 以共用统一路径单例；首启迁移内联在 main（用现成的 Err/util/lfs），不放 core/paths——paths 必须保持纯叶子（不 require 项目内部模块、不裸 pcall），因此没有 paths→core.err 这条边；paths 只依赖 datastorage，不反向依赖任何缓存/feature/UI，双向依赖仍为 0，下一次改动必须 ≤665，只许降不许涨。0.7.58 轮询收口 +1 → 660：ui/feedback→core.subproc，feedback 的子进程退出等待改走 Subproc.watchPid/Poll.every；subproc 早已依赖 core.poll，poll 只依赖 ui/uimanager 与 core.err，未新增双向依赖，双向依赖仍为 0；下一次改动必须 ≤660，只许降不许涨。0.7.28 插件管理增加亮度调节 +3 → 659：menus/update→core.frontlight（探测能力/读写亮度）、core.frontlight→core.err（统一 Safe.safe 兜底）、menus/update→uikit.reader_toolbar（复用 buildLightControl 滑条与圆形按钮）；frontlight 是只依赖 core.err 与外置 Device 的叶子，reader_toolbar 不反向依赖 menus/update，双向依赖仍为 0；下一次改动必须 ≤659，只许降不许涨。0.7.26 漫画图片并发自适应 +1 → 656：pack→uikit.memory 复用既有低内存档位判断（低内存 2 路/普通 3 路），memory 只依赖 core.err/logger，无环；0.7.19 hero 冷启动章号 +1 → 655：cache/meta_cache→core.chapter_no，进度落盘时用统一章号模块算标题口径章号写进书架条目，供首页 hero 卡在 peekChapters 无快照时直接读；chapter_no 是纯数值叶子（不 require 任何 xread 模块），不反向依赖 cache，双向依赖仍为 0。0.7.18 审查修复 +1 → 654：ui_primitives→core.idle，TapBox 跨控件去重收窄到同一输入帧（Idle.frame()）；idle 只依赖 ui/uimanager 与 core/timer/err，不反向依赖任何 UI 模块，双向依赖仍为 0。0.7.17 空闲调度 +3 → 653：新增 core/idle（→core.timer、→core.err）2 条，chapter_cache→idle、comic_open→idle 各 1 条，同时 chapter_cache 不再 require timer（gcSoon 改走 idle）−1，净 +3；idle 只是调度外壳，不反向依赖任何缓存/feature，双向依赖仍为 0。0.7.16 常开卡顿看门狗 +1 → 650：core/perf→core/timer，因为看门狗要每 1s 自调度，而 R5 硬规则不许新增裸 scheduleIn（不可撤、抛错会冒到 UIManager:_checkTasks）；timer 只依赖 ui/uimanager 与 core/err，perf 早已依赖 core/err，未引入环，双向依赖仍为 0。这是本轮唯一一条边。0.7.0 结构改造实测 594；并入 0.6.301/302 后 +4：home/layout→uikit.icon_registry、ui/form_panel→ui.message_box、menus/account→uikit.util、menus/settings→uikit.util；0.7.2 批次 1 把 1,458 行的 feature_book_cache 拆成 cache/{{pack,remove,download,cache_ops,comic_open}} 五个文件后 +21 → 623：增量全是新文件各自的 import 表（原来都列在那一个文件的头部），模块之间的新增耦合只有 feature_book_cache→这五个这一层；0.7.3 把 47 处裸 scheduleIn 收口到 core/timer 后 +17 → 640：就是 17 个文件各多一行 require("xread.core.timer")，timer 自身只依赖 ui/uimanager 与 core/err，没有引入新的环，双向依赖仍为 0。0.7.6 顶栏规格与排布收口后 +7 → 647：home/layout 与 reader_toolbar 各多一条 header_spec、reader_toolbar 多一条 home_header_layout，header_spec 自身三条（ui_scale/tokens/core.err）、home_header_layout 一条（ui_scale）；两页从此共用顶栏规格与排布算法，没有引入新的环，双向依赖仍为 0。0.7.10 方案B 新增 core/comic_read_index（本地话号文件）+2 → 649：comic_open→comic_read_index、comic_read_index→data/json_cache；新模块是纯数据叶子（只依赖 json_cache），未引入环，双书全局保护所需的最小增量。write 话号由 compute_trim 内聚承接，close.lua 不再新增依赖。下一次改动必须 ≤665，只许降不许涨）')

methods = 0
for rel in mods:
    t = __import__("xread_contract").resolve_path(rel, root).read_text(encoding='utf-8')
    methods += len(re.findall(r'function XRead:[A-Za-z_]', t))
check(methods <= BASELINE["xread_methods_max"], f'XRead: 方法数 {methods} 超过棘轮 9（0.8.47 架构收敛第三十四批：main 的 testConnection 迁入 SHARED.services.backend.testConnection，首页 hero 组装迁入 SHARED.services.home.heroInfo，书内设置入口迁入 SHARED.services.book_settings.showPanel，hookMenuOrder/warmup 收为 main 局部函数后实测 9，只许降不许涨；0.8.46 架构收敛第三十三批：settings_log 的 getSetting/saveSetting/shelfLayoutMode 3 个设置读写方法迁入 SHARED.services.settings_log 后实测 14，只许降不许涨；0.8.45 架构收敛第三十二批：feedback 的提示/弹层判定/后台网络调度 4 个方法迁入 SHARED.services.feedback 后实测 17，只许降不许涨；0.8.44 架构收敛第三十一批：comic_open 的漫画预取/回收/延期补全/下载打开 4 个方法迁入 SHARED.services.comic_open 后实测 21，只许降不许涨；0.8.47 架构收敛第三十批：menus/account、cache、more、settings、test、update_wallpaper 与 panels/more_panel 的 7 个菜单入口/面板方法迁入 SHARED.services.menu_entries 后实测 25，只许降不许涨；0.8.41 架构收敛第二十九批：open_book 4 个开书/切书覆盖层方法与 open_chapter 3 个切章/占位填充方法迁入 SHARED.services.open_book / open_chapter 后实测 32，只许降不许涨；0.8.40 架构收敛第二十八批：quick/close 4 个关书方法与 reader_toolbar_ui 4 个工具栏 UI 方法迁入 SHARED.services.reader_close / toolbar_ui 后实测 39，只许降不许涨；0.8.39 架构收敛第二十七批：feature_home 8 个首页方法迁入 SHARED.services.home 后实测 47，只许降不许涨；0.8.38 架构收敛第二十六批：home_ticker 2 个心跳方法与 reader_page 1 个 chrome 刷新方法迁入 SHARED.services.home_ticker / reader_page 后实测 55，只许降不许涨；0.8.33 架构收敛第二十二批：bookshelf_view/shelf_ui 5 个书架构建与展示方法并入 SHARED.services.shelf 后实测 58，只许降不许涨；0.8.37 架构收敛第二十五批：menus/update 10 个更新/启动管理方法迁入 SHARED.services.update / boot 后实测 58，只许降不许涨；0.8.33 架构收敛第二十一批：cache_ops/remove/download 6 个整本缓存、删书与导出方法并入 SHARED.services.cache_ops 后实测 73，只许降不许涨；0.8.31 架构收敛第二十批：menus/server 4 个管理入口与 cache/cover_pipeline 4 个封面流水线方法分别并入既有 SHARED.services.server / SHARED.services.cover 后实测 79，只许降不许涨；0.8.33 架构收敛第十九批：net/backend 16 个方法迁入 SHARED.services.backend 后实测 87，只许降不许涨；0.8.29 架构收敛第十八批实测 103；0.8.33 架构收敛第十七批实测 115；0.8.33 架构收敛第十六批：页脚恢复/页脚应用/目录注入、漫画落点锁、后台缓存追更 12 个方法迁入 SHARED.services.reader_footer/comic_landing/bg_cache 后实测 130，只许降不许涨；0.8.26 架构收敛第十五批：同步/日志/字体/缓存/翻页/启动/内存/封面/地址 9 组服务迁出 XRead，移除 17 个方法后实测 142，只许降不许涨；0.8.25 架构收敛第十四批：日志服务 SHARED.services.settings_log 与书内设置服务 SHARED.services.book_settings 显式化，移除 9 个 XRead 方法后实测 159，只许降不许涨；0.8.24 架构收敛第十三批：书内偏好 getter/setter 内联、工具栏内部回调下沉为模块局部函数、删除死方法后实测 168，只许降不许涨；0.8.4 第八批下沉 traceStart/_traceLine 后实测 180，只许降不许涨）')
# 0.6.246：不依赖 self 的 6 个方法已下沉，不得再以 XRead: 方法形式出现
demoted = ('_cancelOpenBook', '_fetchChapterListAsync', 'openBook', '_closeSwitchOverlay',
           '_beginChapterSwitch', 'openAtChapter', '_watchPlaceholderFill',
    'showAccountManage', 'showCacheManage', 'showMorePanel', 'showSettings',
    'showTestManage', 'syncWallpapers', 'showMoreListPanel',
    '_prefetchComicChapters', 'trimComicCache', '_comicExtendIfNeeded', 'downloadComicAndOpen',
           'showInfo', '_uiHasOverlay', '_spawnNetTask', '_scheduleNetJob',
           'getSetting', 'saveSetting', 'shelfLayoutMode',
           'testConnection', '_makeHeroInfo', 'showBookSettingsPanel', 'hookMenuOrder', 'warmup', 'showHome', '_openHtmlSeamless',
           'listExportedBooks', '_beginChapterTurn', '_endChapterTurn', '_toMiuiBooks',
           'endOfBookTailPlan', 'checkUpdateBest', 'debugLogPath', 'clearComicCache',
           '_globalNightOn', '_currentChapterPageRange', '_bgDirPrefetchCount',
           'dlog', 'dlogw', 'dlogd', 'tlog', 'tlogd',
           '_bookNightOn', '_bookNightSourceDark', '_bookNightCss',
           '_applyReaderChromeNight', '_applyBookNightCss',
           'toggleNightMode', 'toggleBookNightMode',
           '_footerUpdate', '_refreshFooterChapterNow', '_refreshFooterChapterSoon',
           '_forceComicFooterPaint', '_scheduleComicFooterPaint', '_stopFooterGuard', '_cancelComicPrefetch', '_cancelPrefetchCurrent', '_cancelBgDirPrefetch', '_primeComicSidecar', 'traceStart', '_traceLine',
           '_restoreReaderFooter', '_applyReaderFooter', 'ensureReaderFooterVisible', '_startFooterGuard',
           '_syncDocSpanFromToc', '_injectTocFromText', '_installChapterTurnBridge', '_armComicLanding',
           '_landingAtChapterEnd', '_landingAtChapterStart', '_bgFetchChapters', 'startCacheMore',
           'showReadingStats', 'changeFontSize', 'changeLineSpacing', 'jumpChapter', 'jumpToChapter', 'reloadCurrent',
           'refreshCurrentChapter', 'syncProgress', 'switchBookSource', 'openLocalBook', '_installLocalExitHome',
           'localShelfBook', 'saveLocalCover', 'showLocalBooks', 'confirmDeleteLocalBook',
           'showReaderCatalog', 'queueCatalogJump', 'jumpToChapterFromCatalog', 'showCatalog',
           'chapterCacheState', '_notifyCatalogCache', '_prefetchRecentChapters', '_precachePrevChapter',
           '_prefetchAdjacentChapter', '_maybePrefetchAdjacentByPage', '_prefetchCurrentContent', '_openChapterPrefetched',
           'backendAddress', 'clearBackendDown', 'markBackendDown', 'pushConnStatus', 'refreshConnStatus', 'flushConnStatus',
           'showBackendIssue', 'notifyBackendSoftDownOnce', 'withBackend', '_backendUsable', 'runQuiet',
           '_persistAuthState', '_restoreAuthState', '_clearAuthState', 'ensureLogin', '_syncCredentials',
           'showPageManage', 'showServerManage', 'showShelfManage', '_showShelfManageDialog',
           '_fetchCoverAsync', '_queueMissingCovers', '_startCoverRetryLoop', '_stopCoverRetryLoop',
           'removeBookFlow', 'chooseBookToCache', 'doCacheBook', '_confirmRemoveBook',
           '_refreshShelvesAfterRemove', 'downloadBookToDevice',
           'showBookshelf', 'openShelf', '_refreshShelfInBackground', 'showMiuiShelfGrid', 'showBookCatalog',
           'refreshHomeForShelfLayout', 'showBootManage', '_notifyUpdateWhenHomeReady', 'notifyUpdateAvailable',
           'quietUpdateCheck', 'showAboutPanel', '_showAboutPanel', 'checkForUpdateInteractive', 'confirmUpdate', 'applyUpdateFlow',
           '_startHomeTicker', '_stopHomeTicker', '_refreshReaderChromeFromPage',
           'releaseReadingState', '_commitReadProgress', 'closeBookToShelf', 'closeBookToHome',
           '_plateTapOpenMenu', '_flushPlateTapPending', 'showMiuiToolbar', 'showQuickPanel')
for _p in list((root / 'xread').rglob('*.lua')) + [__import__("xread_contract").resolve_path("main", root)]:
    _t = _p.read_text(encoding='utf-8')
    for _n in demoted:
        check(('function XRead:%s(' % _n) not in _t, f'{_n} 仍是 XRead 方法（应已下沉为模块函数）')
        # 任意接收者的方法式调用都要消失（不只 self:，曾有 owner:_beginChapterTurn 这种写法）
        # 设置读写类方法同时是 KOReader LuaSettings 的原生 API（s/G_reader_settings/settings/doc_settings:saveSetting），
        # 这类合法接收者豁免；self/plugin/p 等旧 XRead 接收者仍禁止。
        _bad = re.findall(r'([A-Za-z_][A-Za-z0-9_]*):' + re.escape(_n) + r'\s*\(', _t)
        if _n in ('getSetting', 'saveSetting', 'shelfLayoutMode'):
            _bad = [_r for _r in _bad if not (_r == 's' or _r == 'fake' or _r.endswith('_settings') or _r == 'settings')]
        if _bad:
            check(False, _n + ' 仍被以方法式调用: ' + ','.join(sorted(set(_bad))))

# 0.6.247：把「任意接收者」断言自动化，不再靠人工登记名单。
# 凡是「以普通函数形式定义（含 local function N / 前置声明后的 function N）、全仓却没有任何
# function X:N( 方法定义」的名字，
# 若还被写成 recv:N( 就说明它已下沉但调用点没改（或新引入了同类 bug）。
# 少量标准库方法名（write/read/close 等）不算，避免把 f:write( 误判。
_lib_methods = {'write', 'read', 'close', 'seek', 'flush', 'lines', 'info', 'warn', 'error',
                'debug', 'trace', 'format', 'sub', 'gsub', 'find', 'match', 'rep', 'len',
                'keys', 'open', 'exists', 'stat', 'remove', 'rename', 'mkdir', 'touch'}
_local_defs, _method_defs = set(), set()
_all = {}
for _p in list((root / 'xread').rglob('*.lua')) + [__import__("xread_contract").resolve_path("main", root)]:
    _t = _p.read_text(encoding='utf-8')
    _all[str(_p)] = _t
    # 含「前置声明 + function name(」这种下沉写法，不只看 local function
    _local_defs |= set(re.findall(r'(?m)^\s*(?:local\s+)?function\s+([A-Za-z0-9_]+)\s*\(', _t))
    _method_defs |= set(re.findall(r'function\s+[A-Za-z0-9_.]+[.:]([A-Za-z0-9_]+)\s*\(', _t))
    for _a, _b in re.findall(r'(?m)^\s*([A-Za-z0-9_.]+)\.([A-Za-z0-9_]+)\s*=\s*function', _t):
        _method_defs.add(_b)
_suspects = _local_defs - _method_defs - _lib_methods
_dangling = []
for _path, _t in _all.items():
    for _m in re.finditer(r'\b([A-Za-z_][A-Za-z0-9_]*):([A-Za-z0-9_]+)\s*\(', _t):
        if _m.group(2) in _suspects:
            _dangling.append('%s:%d %s' % (os.path.basename(_path), _t[: _m.start()].count(chr(10)) + 1, _m.group(0)))
check(not _dangling, '存在「已下沉为普通函数、却被方法式调用」的悬空调用: ' + '; '.join(_dangling[:6]))

# 0.6.248：下沉必须落在「明确的模块导出点」上，避免再出现「删了方法其实只是包了个空壳代理」。
# 登记表：被下沉的名字 -> 承接它的模块（该模块必须真的导出这个符号）
_exports = [('xread.core.local_util', 'reapSubProcessAsync'),
            ('xread.uikit.book_map', 'toShelfBooks'),
            ('xread.core.paths', 'debugLogPath'),
            ('xread.core.plog', 'dlog'),
            ('xread.core.plog', 'tlogd'),
            ('xread.reader.reader_night', 'bookNightOn'),
            ('xread.reader.reader_night', 'toggleNightMode'),
            ('xread.reader.reader_footer', 'footerUpdate'),
            ('xread.reader.reader_footer', 'refreshChapterNow')]
for _mod, _sym in _exports:
    _rel = _mod.replace('.', '/') + '.lua'
    _t = (root / _rel).read_text(encoding='utf-8')
    _exported = (('M.%s =' % _sym) in _t) or (('function M.%s(' % _sym) in _t)
    check(_exported, f'{_mod} 未导出 {_sym}（下沉必须落到真实导出点）')
    if _mod == 'xread.core.paths':
        check('require("xread' not in _t, 'core/paths 必须是纯叶子（不得 require 项目内部模块）')
        check('function M.debugLogPath()' in _t, 'paths 必须提供 debugLogPath()')
        # 0.6.253：paths 是兜底路径，不得再往里塞裸 pcall（lint 静态计票，棘轮只剩个位数余量时
        # 兜底代码最容易挤掉正常异常处理的空间）
        check('pcall(' not in _t, 'core/paths 不得使用裸 pcall（请用 require 直取或 Err.safe）')
    if _mod == 'xread.uikit.book_map':
        check('require("xread' not in _t, 'book_map 必须是纯叶子（不得 require 项目内部模块）')
        check('function M.toShelfBooks(books, cover_paths)' in _t, 'book_map 必须保持原签名 toShelfBooks(books, cover_paths)')
    check(('function XRead:%s(' % _sym) not in _t, f'{_sym} 不应再是 XRead 方法')

# 本地化下沉（只在本文件内用，不导出）：这些名字不得跨文件被引用
# 0.6.283：listExportedBooks / _beginChapterTurn / _endChapterTurn 已升级为模块导出
# （xread/quick/local_index.lua、xread/quick/turn.lua），调用方一律显式 require，
# 不再属于「只在本文件内用」的私有符号，故从本清单移除。
_local_only = {'_globalNightOn': 'feature/feature_quick_actions',
               # 0.6.287：这两个私有壳函数随开书链路/后台缓存搬进 session 模块
               '_currentChapterPageRange': 'session/prefetch',
               '_bgDirPrefetchCount': 'session/bg_cache'}
for _name, _home in _local_only.items():
    for _rel, _t in _all.items():
        _r = __import__("xread_contract").normalize_key(os.path.relpath(_rel, str(root)).replace(os.sep, '/'))
        if _r == _home:
            continue
        if re.search(r'\b' + re.escape(_name) + r'\b', _t):
            check(False, f'{_name} 只在本文件用，却出现在 {_r}（应改为模块导出 + 显式 require）')

# 0.6.248：toast 不得再以 XRead 方法/self 形式出现，跨文件调用统一走 MessageBox.toast
for _rel, _t in _all.items():
    check('function XRead:toast(' not in _t, f'{os.path.basename(_rel)} 仍在定义 XRead:toast')
    check('self:toast(' not in _t, f'{os.path.basename(_rel)} 仍在使用 self:toast(')
_toast_calls = sum(_t.count('MessageBox.toast(') for _t in _all.values())
check(_toast_calls >= 8, f'MessageBox.toast 调用点只有 {_toast_calls} 处（应为 12 处）')
check('Paths.set(BOOK_DIR)' in (__import__("xread_contract").resolve_path("main", root)).read_text(encoding='utf-8'), 'main 未把 BOOK_DIR 登记到 core/paths')
# 0.6.253：路径只允许走 core/paths 单例，不得再通过装配 env 透传 BOOK_DIR
_env_bookdir = []
for _p in root.rglob('*.lua'):
    _rel = _p.relative_to(root).as_posix()
    if _rel.startswith('dev/'):
        continue
    if 'env.BOOK_DIR' in _p.read_text(encoding='utf-8', errors='ignore'):
        _env_bookdir.append(_rel)
check(not _env_bookdir, '仍在使用 env.BOOK_DIR 透传: ' + ','.join(sorted(_env_bookdir)))

# 0.6.254：ctx 通道是最后一条 BOOK_DIR 旁路，一并收掉。
# 口径只查「从外部接收」，模块内部把 Paths.bookDir() 存进局部 BOOK_DIR 变量是允许的。
_ctx_bookdir = []
for _p in root.rglob('*.lua'):
    _rel = _p.relative_to(root).as_posix()
    if _rel.startswith('dev/'):
        continue
    if 'ctx.BOOK_DIR' in _p.read_text(encoding='utf-8', errors='ignore'):
        _ctx_bookdir.append(_rel)
check(not _ctx_bookdir, '仍在从 ctx 取 BOOK_DIR: ' + ','.join(sorted(_ctx_bookdir)))
_ctx_block = (__import__("xread_contract").resolve_path("main", root)).read_text(encoding='utf-8').split('Mod232.ctx = {', 1)[1].split('\n}', 1)[0]
check('BOOK_DIR' not in _ctx_block, 'main 的 Mod232.ctx 仍暴露 BOOK_DIR')

print(f'PASS: edges={len(edges)} cycles=0 clamp_leaf=1 xread_methods={methods} dangling=0 export_pts={len(_exports)} toast_calls={_toast_calls}')
PY
rc=$?
if [ "$rc" -ne 0 ]; then
    fail "依赖环/叶子断言失败（rc=$rc）"
else
    log "  依赖环与纯数值叶子断言通过"
fi

case_finish
