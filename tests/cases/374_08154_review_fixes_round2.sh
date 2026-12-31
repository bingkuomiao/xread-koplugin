#!/bin/bash
# TC-374 0.8.154 审查建议修复：漫画/开书反馈竞态、缓存与进度、封面鉴权、更新回滚、静默探活
CASE_ID="374_08154_review_fixes_round2"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-374 0.8.154 审查建议修复轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(key): return C.read_text(key, plugin)

# 1) 漫画旧尝试迟到 drop_stale 不得清理新尝试：只处理当前 open_ctx
co = read("feature/cache/comic_open")
drop = co[co.index("local function drop_stale"):co.index("local function finish_attempt(abort)")]
assert "stale_ignore" in drop and "stale_drop" in drop
assert drop.index("if self._comic_open_ctx ~= open_ctx then return end") < drop.index("cancelSlowFeedbacks(self)"), \
    "drop_stale 仍会跨尝试清理定时器/加载牌"
assert "guard(function() ComicPlate.close(\"stale\") end)" in drop
assert "ComicCache.clearDone(path); ComicCache.clearMan(path)" in co, "坏包清理未同时清 manifest"

# 3) 轮询只在子进程/预取任务已结束时才删除不完整包，避免 rename 与 writeMan 窗口误删
assert "if ComicCache.packOk(path) and not alive then" in co, "异步轮询仍可能在子进程存活时删包"
assert "if ComicCache.packOk(path) and not job_alive then" in co, "预取等待轮询仍可能在任务存活时删包"
assert "if ComicCache.packOk(path) and not still then" in co, "join 轮询仍可能在子进程存活时删包"
assert co.index("local alive = not ffiutil.isSubProcessDone(pid, false)") < co.index("if ComicCache.packOk(path) and not alive then")

# 2) 开书登录等待期间不得叠漫画牌/小说等待卡，登录成功后重新计时；知道了仅收起提示
ob = read("session/open_book")
assert "local scheduleSlowFeedback = function() if plate_wanted then" in ob
assert "end end; scheduleSlowFeedback()" in ob
login = ob[ob.index("local login_prompt = { box = nil, cancelled = false, handle = {} }"):]
login = login[:login.index("SHARED.services.backend.ensureLoginAsync")]
assert "cancelSlowFeedback(self); ProgressToast.close_if(\"open_book\")" in login, "登录分支未收起开书慢提示"
assert "ComicPlate.close(\"login\")" in login, "登录分支未收起漫画加载牌"
assert "on_close = function() if login_prompt.box then login_prompt.box = nil end end" in login, "知道了仍会取消开书"
assert "open_login_done = true; scheduleSlowFeedback()" in ob, "登录成功后未重排慢提示"

# 4) 跨章进度同步：书架与上传 payload 不再携带旧章 position/title
mc = read("cache/meta_cache")
assert "if zero and zero ~= prev_idx then b.durChapterPos = 0 end" in mc, "切章未重置 durChapterPos"
assert "b.durChapterTitle = tostring(title)" in mc, "切章未同步 durChapterTitle"
assert "if li ~= ri then remote_b.durChapterPos" in mc, "mergeShelf 未合入 position"
assert "remote_b.durChapterTitle = local_b.durChapterTitle" in mc, "mergeShelf 未合入 title"
cl = read("quick/close")
assert "if idx - 1 ~= prev_dur then bk.durChapterPos = 0 end; bk.durChapterIndex = idx - 1" in cl
assert "bk.durChapterTitle = tostring(ch_now.title or ch_now.name)" in cl
client = read("net/client")
assert "tonumber(book.durChapterIndex) == tonumber(index)) and book.durChapterPos" in client
assert "book.durChapterTitle and (tonumber(book.durChapterIndex) == nil or tonumber(book.durChapterIndex) == tonumber(index))" in client

# 5) 封面鉴权失败不进入 30 分钟硬失败，登录/切换账号清理负缓存
cc = read("cache/cover_cache")
assert 'return nil, "NEED_LOGIN"' in cc, "封面鉴权失败未区分 NEED_LOGIN"
assert 's:find("NEED_LOGIN", 1, true) == nil' in cc, "HTTP 400 NEED_LOGIN 仍被当作硬失败"
assert "function CoverCache:clearAllFailed() failed_until = {} end" in cc
bk = read("net/backend")
assert bk.count("self.cover_cache:clearAllFailed()") >= 2, "登录成功/账号切换未清理封面失败缓存"

# 6) 更新回滚失败不吞：保留 journal/备份供下次启动恢复
up = read("menus/updater_package")
rollback = up[up.index("if not okall then"):up.index("error(changed, 0)")]
assert "local failed_rb = {}" in rollback and "if not restored then failed_rb" in rollback
assert "if #failed_rb == 0 then probe(os.remove, journal_path); removeTree(backup_dir)" in rollback
assert "rollback incomplete, keep journal" in rollback
assert rollback.index("if #failed_rb == 0") < rollback.index("probe(os.remove, journal_path)"), \
    "回滚失败仍会无条件删除 journal"

# 7) quiet 冷却分支不弹服务异常；8) gc_lru 零额度仍清空散落缓存
assert "notifyBackendDown(self, cooling, opts.quiet == true)" in bk
jc = read("data/json_cache")
gc = jc[jc.index("function M.gc_lru"):jc.index("注意：调用方仍需")]
assert "if limit <= 0 then return 0 end" not in gc, "gc_lru 零额度仍跳过回收"

print("review_fixes_round2=PASS")
PY
[ "$?" -eq 0 ] || fail "0.8.154 审查建议修复契约未通过"

case_finish
