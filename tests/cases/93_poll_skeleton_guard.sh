#!/bin/bash
# TC-93 0.6.244-245 轮询骨架收口（静态）
# 0.6.244：五个现场接入 xread/core/poll.lua 的 Poll.every；0.6.245：feature_book_cache 余 3 处、
#          main 余 3 处一并收口。至此全仓不再有「自己 schedule 自己」的 poll 闭包。
# 验收：
#   1) xread/core/poll.lua 为叶子（只 require ui/uimanager），提供 M.every(interval, step, first)；
#   2) 10 个现场全部走 Poll.every；首跳 != 后续间隔的两处必须保留 first 参数；
#   3) 全仓不得再有 `local function poll` 或 `UIManager:scheduleIn(<数字>, poll)`；
#   4) Poll.every 使用点 == 10（棘轮，新增轮询必须复用骨架）。
CASE_ID="93_poll_skeleton_guard"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-93 轮询骨架收口"

python3 - "$PLUGIN_SRC" <<'PY'
import re, sys, glob, os
from pathlib import Path

root = Path(sys.argv[1])

def check(cond, msg):
    if not cond:
        print('FAIL: ' + msg)
        sys.exit(1)

def read(rel): return __import__("xread_contract").read_text(rel, root)

poll = read('core/poll')
check('function M.every(interval, step, first, scope)' in poll, 'poll.lua 未提供 M.every(interval, step, first, scope)')
check('require("ui/uimanager")' in poll, 'poll.lua 未接 ui/uimanager')
# 0.6.259：poll.lua 允许且只允许 require xread.core.err —— step 抛错时「记一次 + 停止轮询」，
# 不然异常会从定时器回调冒到 UIManager（弹框 + 拆阅读器）。err 本身只依赖 logger，不引入环。
poll_deps = sorted(set(re.findall(r'require\("(xread[^"]*)"\)', poll)))
check(poll_deps == ['xread.core.err'], f'poll.lua 只允许依赖 xread.core.err，实际 {poll_deps}')

# (文件, 期望的 Poll.every 头部, 该文件出现次数, 是否必须有 first 参数)
# 0.7.41：异步子进程场景（async_http/backend_probe/update）统一改走 Subproc.watch，
# 内部仍复用 Poll.every；直接调用点由 11 降为 9（含 subproc 自身 1 处）。
# 0.7.58：feedback 的 pid 等待收口为 Subproc.watchPid，subproc 内新增第 2 处。
sites = [
    ('cache/cover_pipeline', 'Poll.every(0.1, function()', 1, False),
    # 0.7.2：漫画链路的 4 处 Poll.every 随 feature_book_cache 拆分搬进 feature/cache/comic_open.lua
    ('feature/cache/comic_open_prefetch', 'Poll.every(0.8, function()', 1, False),
    ('feature/cache/comic_open', 'Poll.every(0.4, function()', 3, False),
    # 0.6.287：这两处原本在 main.lua，已随后台缓存/预取搬进 session/
    ('session/bg_cache', 'Poll.every(0.3, function()', 1, False),
    ('session/prefetch', 'Poll.every(0.2, function()', 2, False),
    ('feature/feature_home', 'Poll.every(0.15, function()', 1, False),
    ('menus/cache', 'Poll.every(0.15, function()', 1, False),
    # 0.7.58：Subproc.watchPid 复用同一 Poll.every 骨架等待无结果文件的后台 pid。
    ('core/subproc', 'Poll.every(interval, function()', 2, False),
]
total = 0
for rel, head, times, needs_first in sites:
    t = read(rel)
    # 0.6.288：session/ 下的模块从 session.deps 取 Poll（D.Poll），不再各自 require
    has_poll = ('require("xread.core.poll")' in t) or ('require("xread.core." .. "poll")' in t) or ('deps.Poll' in t) or (
        'D.Poll' in t and 'xread.session.deps' in t)
    check(has_poll, f'{rel} 未拿到 xread.core.poll（既没 require 也没走 session.deps）')
    n = t.count(head)
    check(n == times, f'{rel} 的 {head} 出现 {n} 次（应 {times}）')
    total += n
    if needs_first:
        # 该现场的首跳延迟必须作为第三参保留：..., end, 0.1)
        check('end, 0.1)' in t, f'{rel} 丢失首跳延迟 end, 0.1)')

check(total == 12, f'Poll.every 接入点 {total} 个（棘轮 12）')

# 0.7.41：异步子进程场景走 Subproc.watch（内部复用 Poll.every），逐个守住调用点。
watch_sites = [
    ('net/async_http', 'Subproc.watch(pid, {', 1, 'interval = .15, first = .1'),
    ('net/backend_probe', 'Subproc.watch(pid, {', 1, 'interval = .12, first = .1'),
    ('menus/update', 'Subproc.watch(pid, {', 1, 'interval = .3, timeout = 25'),
    ('menus/update_jobs', 'D.Subproc.watch(pid, {', 2, 'interval = .15, first = .1'),
    ('menus/update_wallpaper', 'Subproc.watch(pid, {', 1, 'interval = .15, first = .1'),
]
for rel, head, times, param in watch_sites:
    t = read(rel)
    check('require("xread.core.subproc")' in t or 'Subproc = deps.Subproc' in t or 'D.Subproc.watch' in t,
          f'{rel} 未拿到 xread.core.subproc')
    check(t.count(head) == times, f'{rel} 的 {head} 出现 {t.count(head)} 次（应 {times}）')
    check(param in t, f'{rel} 丢失子进程轮询参数 {param}')

bad = []
for f in glob.glob(str(root / 'xread/**/*.lua'), recursive=True) + [str(__import__("xread_contract").resolve_path("main", root))]:
    rel = os.path.relpath(f, str(root)).replace(os.sep, '/')
    if rel == 'core/poll':
        continue
    t = __import__("xread_contract").resolve_path(rel, root).read_text(encoding='utf-8')
    if re.search(r'local function poll\w*\(', t) or re.search(r'UIManager:scheduleIn\([0-9.]+, poll', t):
        bad.append(rel)
check(not bad, '仍有自递归 poll 闭包: ' + ','.join(bad))

print(f'PASS: poll_leaf=1 sites={total} self_recursive=0')
PY
rc=$?
if [ "$rc" -ne 0 ]; then
    fail "轮询骨架断言失败（rc=$rc）"
else
    log "  轮询骨架收口断言通过"
fi

case_finish
