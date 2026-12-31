#!/bin/bash
# TC-333 0.8.117 第2-3天：Batch3 生命周期 (A1-A9/E6/E7/E9) + Batch4 缓存身份 (B1-B11)
CASE_ID="333_08117_day23_batch34"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-333 0.8.117 Batch3+4 定向契约"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess, tempfile
from pathlib import Path
import xread_contract as C

root = Path(os.environ["PLUGIN_SRC"])
def read(rel): return C.read_text(rel, root)

# B1/B2/B3 chapter_cache: 无头分片带 url 不命中；剥头后正文仍须过 MIN_BYTES；open 失败不得判 true
cc = read("cache/chapter_cache")
has_src = cc[cc.index("function ChapterCache:has"):cc.index("function ChapterCache:get")]
assert "local f = io.open(path, \"r\")" in has_src, "B3 has 未读取身份头"
assert has_src.index("if not f then return false end") < has_src.index("local first = f:read(\"*l\")"), "B3 未按打开失败返回 false"
assert "if data:sub(1, #HEAD) ~= HEAD then\n            Safe.probe(os.remove, path)\n            return nil" in cc, "B1 get 仍放行无头分片"
assert "if not body or #body < MIN_BYTES then\n        Safe.probe(os.remove, path)\n        return nil" in cc, "B2 剥头后正文未复核 MIN_BYTES 并清理短片"
assert "(tonumber(attr.size) or 0) - #first - 1 < MIN_BYTES" in cc, "B2 has 未按剥头后正文字节数与 get 对齐"

# B4 关书裁剪窗口不得小于 max_chapters
cl = read("quick/close")
assert "math.max(20, tonumber(SHARED.services.settings_log.getSetting(self, \"max_chapters\", \"3\")) or 3)" in cl, "B4 裁剪窗口仍固定 ±20"

# B5 bg_cache: hotReload 成功回调后才推进 doc_last，失败回滚并记原因
bg = read("session/bg_cache")
assert "进 reload 前禁止推进 doc_last" not in bg
assert "local function reloadCommitted(job, ui)" in bg, "B5 缺少热重载提交/回滚封装"
assert "if not hotReload(ui, job.path, commit) then" in bg and 'Plog.dlogw("bg_reload", "rollback reason=%s"' in bg, "B5 hotReload 失败未回滚/记录"
assert 'SHARED.session:set("doc_last", SHARED.session:get("file_last"))' not in bg[bg.index("if job.want_reload then"):bg.index("if job.next > job.last then", bg.index("if job.want_reload then"))], "B5 仍在 hotReload 前推进 doc_last"

# B6/B7/B8 漫画预取：任务键含目录指纹、跳过/完成统一判身份与完整、缺页不标 done、writeMan 带 index
cp = read("feature/cache/comic_open_prefetch")
assert "local function packGood(path, book_key, ch, target)" in cp, "B7 缺少统一 packGood 判定"
assert "ComicCache.identityOk(path, book_key, ch and (ch.url or ch.chapterUrl) or \"\", target)" in cp, "B7 预取跳过未校验身份"
assert "local key = book_key" in cp and "fingerprint" in cp, "B6 预取任务键未含目录指纹"
assert "expect > 0 and okn >= expect and fail == 0" in cp, "B8 缺页包仍标 .done"
assert "index = target," in cp, "B10 预取写 .man 未带 index"

# B9 comic_open: 写 session 前校验包身份；坏包清标记后重排下载
co = read("feature/cache/comic_open")
assert "local function identityGood(path)" in co, "B6/B9 缺少统一身份校验"
i_ident = co.index("local function identityGood(path)")
i_sess = co.index('SHARED.session:set("book", book)')
assert i_ident < i_sess and "if not identityGood(path) then" in co[i_ident:i_sess], "B9 写 session 前未校验包"
assert "api.downloadAndOpen(self, book, chapters, start_index, after_open)" in co, "B9 坏包后未重排当前话"
assert "if ComicCache.packOk(path) and identityGood(path) then" in co, "B6 等待/join 预取后未校验身份"

# B10/B11 comic_cache: identityOk 校验 index/空字段；removePack 删除成功才清附属
cm = read("cache/comic_cache")
assert "function M.identityOk(path, book_url, chapter_url, want_index)" in cm, "B10 identityOk 未校验 index"
assert 'if want_book ~= "" and (not man.book or man.book == "" or man.book ~= want_book) then' in cm, "B10 空 book 仍当通配符"
assert 'if want_ch ~= "" and (not man.chapter or man.chapter == "" or man.chapter ~= want_ch) then' in cm, "B10 空 chapter 仍当通配符"
assert "if want_index ~= nil and tonumber(man.index) ~= tonumber(want_index) then return false, \"index_mismatch\" end" in cm, "B10 未校验话号"
assert "local ok, removed = Safe.probe(os.remove, path)\n    if not ok then return false end\n    if not removed then" in cm, "B11 删包失败仍清附属"

# A1/A5/A6/A2 open_book: 跨书结算、章号夹紧、按书 key+代次开书锁、关闭/失败释放
ob = read("session/open_book")
assert "api._settlePreviousBook = function(self, book)" in ob, "A1 缺少跨书结算"
assert "self._opening_book_key = tostring((book and (book.bookUrl or book.name)) or \"\")" in ob, "A6 开书锁未按书 key 管理"
assert "if self._opening_book and self._opening_book_key == incoming_key then" in ob, "A6 同书才去重"
assert "local function clamp_chapter(i)" in ob, "A5 缺少统一章号夹紧"
assert "book.durChapterIndex = start - 1" in ob and "updateShelfProgress(\n                        book.bookUrl or book.name, start - 1" in ob, "A5 云端章号未夹紧即落账"
assert "job.path == expected_pack" in ob, "A6 漫画守卫未校验路径归属"
assert "ProgressToast.show(T(_(\"正在打开 %1\"), tostring(book.name or \"\")" in ob, "A6 开书等待缺少可见加载状态"
assert "api._cancelOpenBook = function(self)\n    cancelSlowFeedback(self)\n    self._opening_book = false\n    self._opening_book_key = nil" in ob, "A3/A4 取消开书未彻底释放"

# A2 open_html: 关书/换书使 open_gen 作废并关闭 open_html 作用域定时器
oh = read("feature/feature_open_html")
assert 'local open_scope = L.open("open_html", "open_html")' in oh, "A2 open_html 仍用 app 作用域"
assert "if not SHARED.services.lifecycle or true then" not in oh
assert "local target_path = tostring(path or \"\")" in oh and "if self._open_target_path ~= target_path then return end" in oh, "A2 resumeAndThen 未校验目标路径"

# A3/A4/E9 open_chapter: 进行中打开才去重；失败统一收口释放锁/加载牌；可立即重试
oc = read("session/open_chapter")
assert "if self._open_chapter_inflight == _open_key then" in oc, "A3/E9 仍按 0.6s 时间去重"
assert "self._open_chapter_at or 0" not in oc, "A3/E9 仍残留 0.6s 固定去重"
assert "local function fail_switch(msg)" in oc and "fail_switch(_(\"正文获取失败" in oc, "A4 失败路径未统一收口"
assert oc.count("SHARED.services.open_book._abortOpenAttempt(self)") >= 2 and oc.count("SHARED.services.open_book._finishOpenAttempt(self)") >= 1 and "api._finishOpenAttempt(self)" not in oc, "A4 失败/成功路径未释放开书使能锁"
assert "self._open_chapter_inflight = nil" in oc, "A3 完成/失败未清进行中状态"

# A7 本地书退出统一清单次流程
lb = read("quick/local_books")
assert 'SHARED.session:set("local_reading", nil)' in cl[cl.index("api.closeBookToShelf"):], "A7 返回书架未先清 local_reading"
assert "local was_local = SHARED.session:get(\"local_reading\") ~= nil" in cl, "A7 本地书首页退出未识别"
assert "if not was_local and not direct and SHARED.runtime:get(\"shelf_view\")" in cl, "A7 本地书仍先开书架再改道首页"

# A8 close: 关书完整清换章状态；路径缺失兜底释放
assert "local function clearChapterTurn(reason)" in cl, "A8 缺少换章状态完整清理"
assert '"_end_turn_path"' in cl and 'SHARED.tasks:set("chapter_turn", k, nil)' in cl, "A8 未清 _end_turn_path"
assert 'api.releaseReadingState(self, "close_book_nopath", true)' in cl, "A8 路径缺失直接 return 漏释放"

# A9 进度单次快照/序号代次提交（上传单飞队列，按 auth epoch 隔离）
assert "local commit_seq = (self._progress_commit_seq or 0) + 1" in cl, "A9 进度提交无序号"
assert "self._progress_commit_seq = commit_seq" in cl, "A9 未记录提交序号"
assert "local startProgressUpload" in cl and "if self._progress_upload_active then return true end" in cl, "A9 进度上传未串行化"
assert "api._queueProgressUpload = function(self, payload)" in cl and "local cur = self._progress_upload_pending" in cl and "self._progress_upload_pending = payload" in cl, "A9 进度上传未合并 pending 最新一条"
assert "local queued = api._queueProgressUpload(self, {" in cl and 'if queued then\n                self._progress_uploaded_sig = sig' in cl, "A9 入队成功未标记上传签名"

# E6 等待开书期间加载状态与取消/替换旧尝试
assert "self._open_request_gen = (self._open_request_gen or 0) + 1" in ob, "E6 开书请求未按代次管理"
assert "if self._open_attempt_gen ~= attempt_gen then return end" in ob, "E6 打开回调未校验尝试代次"

# E7 refresh 去重按 view/book/chapter 维度且只拦进行中
ro = read("quick/reading_ops")
assert "local refresh_key = book_key .. \"#\" .. path" in ro, "E7 刷新仍按全局 1.5s 去重"
assert "self._refresh_chapter_at" not in ro, "E7 仍残留 1.5s 去重时间窗"
assert "if self._refresh_inflight_key == refresh_key then" in ro, "E7 未按当前刷新任务判重"

# 0.8.120 反馈修复：本地书不走服务端缓存；开章合并上限回正；夜间文字清底（0.8.138 起章节切换改 UPDATE_MODE_FULL 硬件全刷）
oc = read("session/open_chapter")
assert "local span = math.max(4, max_chapters)" in oc, "开章合并未按 max_chapters 收敛"
assert "index + max_chapters * 4 - 1" not in oc, "开章合并仍按 max_chapters*4 放大"
co = read("feature/cache/cache_ops")
assert 'LocalUtil.isLocalBook(book, SHARED.session:get("local_reading"))' in co, "本地书缓存未拦截"
rp = read("uikit/repaint")
assert 'night text full' in rp and 'night_call_full(orig, self, nil, dither)' in rp, "夜间文字章节切换未改为硬件 FULL 全刷"
assert "keep_protect" in read("cache/comic_cache"), "全局漫画回收未实现超额度让位"
# 语法校验
lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("cache/chapter_cache", "cache/comic_cache", "cache/meta_cache", "cache/chapter_state",
            "session/open_book", "session/open_chapter", "session/prefetch", "session/bg_cache",
            "feature/feature_open_html", "feature/cache/comic_open_prefetch", "feature/cache/comic_open",
            "quick/close", "quick/reading_ops", "quick/local_books"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(rel, root)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("day23_batch34=1")
PY
[ "$?" -eq 0 ] || fail "0.8.117 Batch3+4 契约未通过"

case_finish