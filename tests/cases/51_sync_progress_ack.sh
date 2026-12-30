#!/bin/bash
# TC-51 同步进度卡（0.6.210 补丁）
# 断言：同步进度卡底部有「知道了」(ack=true)，同步结束后卡片自动关闭（sync_progress_closed=1）。
CASE_ID="51_sync_progress_ack"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-51 同步进度卡知道了/自动关闭"

emu_start "home" "home_sync"
emu_wait_mark "flow=home_sync done" 240
emu_wait_mark "sync_progress_closed=1" 120
emu_settle 3
assert_no_fatal

grep -q 'progress_card buttons=false ack=true' "$EMU_LOG" \
    || fail "同步进度卡未生成「知道了」按钮区（ack=true 缺失）"
grep -q 'sync_progress_closed=1' "$EMU_LOG" \
    || fail "同步结束后进度卡没有自动关闭"
grep -q 'flow=home_sync done' "$EMU_LOG" \
    || fail "同步 flow 未跑完"
grep -q 'progress_update text=正在同步 1/' "$EMU_LOG" \
    || fail "进度卡没有从 0 刷到 1（首本开始前未更新）"
grep -q 'progress_force=1' "$EMU_LOG" \
    || fail "同步进度更新没有强制上屏，可能被阻塞请求挡住"

# 0.7.45 同步契约：同步复用首份远端书架，不再阻塞拉第二次；关书自动上报进度
grep -q 'home.shelf.fresh' "$(xread_src feature/feature_home)" \
    && fail "同步仍在拉第二次 getBookshelf（应复用同步前快照）"
grep -q 'local current = self.meta_cache:getShelf(nil) or local_books' "$(xread_src feature/home_sync)" \
    || fail "同步结束未重新读取当前本地书架合并写回"
grep -q 'mergeShelf(remote, current)' "$(xread_src feature/home_sync)" \
    || fail "同步结束未用首份远端快照合并写回"
grep -q 'sameUrls(orderUrls(current), sync_urls)' "$(xread_src feature/home_sync)" \
    || fail "同步结束清理排序 dirty 未校验上传顺序与当前顺序一致"
grep -q 'client:reorderBooks(local_order)' "$(xread_src feature/home_sync)" \
    || fail "同步未把本地书架顺序推送到后端（多前端顺序一致）"
grep -q 'on_order_dirty' "$(xread_src main)" || fail "main 未挂载 order_dirty 通知钩子"
grep -q 'SHARED.hooks:register("scheduleSilentOrderSync"' "$(xread_src feature/feature_home)" || fail "缺少静默同步排序调度入口"
grep -q 'Subproc.in_child' "$(xread_src feature/home_sync)" || fail "静默同步未防子进程内重复调度"
grep -q 'order_dirty' "$(xread_src cache/meta_cache)" || fail "书架缓存缺少 order_dirty 持久化"
grep -q 'self._scheduleIdle("home.silent_order"' "$(xread_src feature/home_sync)" || fail "静默同步排序未走空闲队列"
grep -q 'quiet = 2.0' "$(xread_src feature/home_sync)" || fail "静默同步排序缺少空闲 quiet 阈值"
grep -q 'auto_sync close' "$(xread_src quick/close)" \
    || fail "关书未自动上报最后进度"

# 0.7.46：首页更新与同步走子进程，避免阻塞 UI；阅读内手动同步同步写本地缓存
grep -q 'local function fetchShelfAsync(plugin, cb)' "$(xread_src feature/home_sync)" \
    || fail "首页更新缺少子进程异步拉书架封装"
grep -q 'local function syncProgressAsync(plugin, local_books, no_push, cb, scope)' "$(xread_src feature/home_sync)" \
    || fail "首页同步缺少子进程异步执行封装"
grep -q 'updateShelfProgress(book.bookUrl or book.name, zero' "$(xread_src quick/reading_ops)" \
    || fail "阅读内手动同步未同步更新本地进度缓存"

case_finish
emu_stop
