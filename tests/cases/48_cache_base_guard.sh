#!/bin/bash
# TC-48 缓存基类守卫（0.6.210 / P4）
# 断言：data/json_cache.lua 存在；四套缓存都 require 它；四文件行数合计较 1,666 下降 ≥15%。
# 0.6.280 复核：baseline 1666 仍是去重前的口径；0.6.278 给 meta_cache 加 pickRecent、
# 0.6.280 给 cover_cache 加 stats/trim（封面缓存首次有上限），是新增能力不是重复代码，
# 因此把上限从 1416（-15%）放宽到 1520（-8.8%），仍守住「不许回到 1666」。
CASE_ID="48_cache_base_guard"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-48 缓存基类守卫"
cd "$PLUGIN_SRC" || { fail "无法进入 $PLUGIN_SRC"; case_finish; exit 0; }

[ -f "$(xread_src data/json_cache)" ] || fail "缺少 data/json_cache"

for f in chapter_cache meta_cache comic_cache cover_cache; do
    # 0.7.0：四套缓存搬进 xread/cache/，路径跟着走
    grep -q 'require("xread.data.json_cache")' "xread/cache/$f.lua" \
        || fail "$f.lua 未接入 json_cache 基类"
done

sum=$(wc -l "$(xread_src cache/chapter_cache)" "$(xread_src cache/meta_cache)" "$(xread_src cache/comic_cache)" "$(xread_src cache/cover_cache)" | awk '/total/{print $1}')
log "  cache lines sum=$sum (baseline 1666, target <=1580)"
# 0.6.289：meta_cache 新增 peekChapters（内存目录快照）+ _memoChapters，
# 首页「最新章节」不再为一行字读盘解 JSON；上限按 1520 -> 1535 微调。
# 0.6.298/299：chapter_cache 加 detachNotify（子进程写片前摘 onPut）+ 无头分片不算命中，
# 两段共 +6 行，上限放到 1550。仍是「不许回到 1666」。
# 0.7.18：comic_cache 补 EOCD 末尾合法记录校验（伪签名不再抢先）+ removePack 返回真实
# 删除结果 + trimBook/trimGlobal 按真实删除计数，+22 行，上限放到 1580（仍 -5.2%）。
[ "$sum" -le 1580 ] || fail "四套缓存合计 $sum 行，超过放宽后的上限 1580（baseline 1666）"

grep -q 'local function uniqSuffix' "$(xread_src cache/meta_cache)" && fail "meta_cache 仍保留本地 uniqSuffix"
grep -q 'local function purgeDirDeep' "$(xread_src cache/chapter_cache)" && fail "chapter_cache 仍保留本地 purgeDirDeep"
# 0.7.58：目录内存快照增加 mtime/TTL/total 元数据，重复 getChapters 命中内存时不再读 hdr/JSON。
grep -q 'memo_meta = memo and (self._chapters_memo_meta or {})\[path\]' "$(xread_src cache/meta_cache)" \
    || fail "meta_cache 缺少目录 memo 元数据快路径"
# 0.8.135：目录 memo 改为文件指纹（mtime+size+ino+change），覆盖同秒写入与子进程原子替换。
grep -q 'fp == memo_fp' "$(xread_src cache/meta_cache)" \
    || fail "meta_cache 目录 memo 未校验文件指纹"
grep -q 'self._chapters_memo_meta\[path\] = { time =' "$(xread_src cache/meta_cache)" \
    || fail "meta_cache 目录 memo 未保存 time/mtime"
grep -q 'if self._chapters_memo_meta then self._chapters_memo_meta\[path\] = nil end' "$(xread_src cache/meta_cache)" \
    || fail "meta_cache 删除目录缓存后未清理 memo 元数据"

# 0.7.7：目录页封面必须能复用书架已下好的任意尺寸封面。0.7.5 实测《晋时归》
# 书架有图、目录却「无封面」——catalog 只按精确尺寸 pathFor + 手扫 12 尺寸，
# 没走 bestPathFor 的 anyPathFor 兜底。锁住目录页改用 bestPathFor。
grep -q 'cover_cache:bestPathFor' "$(xread_src host/catalog)" \
    || fail "目录页未用 bestPathFor（书架有图目录却显示无封面）"

# 0.7.8：漫画额度回收 = 相邻窗口无条件留 + 窗口外散落包 LRU 淘汰。
# 窗口 = 当前话-1 / 当前话 / 当前话+1..+comic_chapters 配置话数（不写死 3）。
# 0.7.5 实测预取落 i=6 那次 trim 删掉正在 switch 打开的第 9 话包（闪文件管理器 +
# 目录灰底乱跳）；0.7.7 只 pin 当前话，0.7.8 连相邻窗口一起 pin，散落包按 LRU 收。
grep -q 'extra_protect' "$(xread_src cache/comic_cache)" \
    || fail "comic_cache.trimBook 不支持额外保护话号（可能删掉正在读的话）"
# 0.7.15（缓存融合）：保护判定与 LRU 排序下沉到 data/json_cache.plan_evict，
# comic_cache 只负责「哪些文件算一话 + 删完清 .done/.man」。断言跟着搬到新家，
# 语义不变：受保护项一律不动、散落包按 mtime 旧优先、窗口形状只在一处定义。
grep -q 'if not protect\[k\] then spill\[#spill + 1\] = it end' "$(xread_src data/json_cache)" \
    || fail "plan_evict 未跳过受保护项（可能删掉正在读/相邻窗口的话）"
grep -q '(a.mtime or 0) < (b.mtime or 0)' "$(xread_src data/json_cache)" \
    || fail "散落包未按 LRU（mtime 旧优先）淘汰"
grep -q 'SHARED.session:get("index")' "$(xread_src feature/cache/comic_open)" \
    || fail 'trimComicCache 未把当前阅读话 SHARED.session:get("index") 纳入保护窗口'
grep -q 'comic_chapters' "$(xread_src feature/cache/comic_open)" \
    || fail "保护窗口的后续话数未取 comic_chapters 配置（写死话数）"
grep -q 'for k = -1, ahead' "$(xread_src data/json_cache)" \
    || fail "窗口形状未覆盖前一话到配置话数的后续话（0.7.15 起在 json_cache.window）"
grep -q 'protect = pinned' "$(xread_src cache/comic_cache)" \
    || fail "trimGlobal 未把保护路径交给 plan_evict（可能删掉窗口内的话）"

# 0.7.9 ①：容量上限按磁盘真实总量算。0.7.8 只累加 protected，散落包从未计入，
# comic_cache_mb 形同虚设（实测 15MB/mb=12 仍 over=0）。锁住 total 计入所有包 +
# drop 统一扣减，防止回退。
grep -q 'total = total + (it.size or 0)' "$(xread_src data/json_cache)" \
    || fail "plan_evict 的 total 未计入所有项（容量上限会失效）"
grep -q 'total = total - (it.size or 0)' "$(xread_src data/json_cache)" \
    || fail "plan_evict 的 drop 未从 total 扣减（容量上限会失效）"

# 0.7.9 ②：切话按当前起点重排预取队列，不再 append 尾部造成乱序落盘。
grep -q 'order_by_near(job.order, from_index)' "$(xread_src feature/cache/comic_open_prefetch)" \
    || fail "预取队列未按锚点重排（切话后旧方向任务排在队首→落盘乱序）"
grep -q 'math.abs(a - anchor)' "$(xread_src feature/cache/comic_open_prefetch)" \
    || fail "队列重排纯函数未以锚点算距离（近的话未优先）"

# 0.7.9 ③：around（刚落盘话）只在阅读窗口内才 pin，窗口外散落话不无条件保护。
grep -q 'around_in_window' "$(xread_src feature/cache/comic_open)" \
    || fail "around 未做窗口内判定（乱序落盘的远处话可能被无条件 pin）"
grep -q 'not reading or around_in_window' "$(xread_src feature/cache/comic_open)" \
    || fail "around 保护未收紧到窗口内"

# 0.7.10 待做一：跳章裁剪。锚点必须是 start_index（不是 from_index / 未更新的 SHARED.session:get("index")），
# 两批入队后统一裁一次，保护集合 = 锚点窗口 ∪ 本次入队区间。
grep -q 'prune_comic_order' "$(xread_src feature/cache/comic_open_prefetch)" \
    || fail "缺少跳章裁剪的队列裁剪纯函数 prune_comic_order"
grep -q 'trim_comic_prefetch(SHARED, job, ahead, anchor, ranges)' "$(xread_src feature/cache/comic_open_prefetch)" \
    || fail "跳章裁剪未接入子进程终止逻辑"
grep -q 'trim_queue(SHARED, SHARED.tasks:get("_comic_job"), math.max(0, batch), start_index, ranges)' "$(xread_src feature/cache/comic_open)" \
    || fail '两批入队后未按 start_index 统一裁剪（可能互相删或踩旧 SHARED.session:get("index")）'
grep -q 'trim_queue(SHARED, cjob, ahead, start_index, { { start_index, start_index } })' "$(xread_src feature/cache/comic_open)" \
    || fail "wait_prefetch 跳回时未按 start_index 裁剪目标话"
# 裁剪纯函数必须用 anchor（不是 SHARED.session:get("index")/from_index）算窗口。
grep -q 'local idx = anchor + k' "$(xread_src feature/cache/comic_open_prefetch)" \
    || fail "跳章裁剪未以稳定锚点算保护窗口"

# 0.7.10 待做二（方案B）：全局回收按所有书窗口保护 + 本地话号文件。
[ -f "$(xread_src data/comic_read_index)" ] || fail "缺少本地话号文件模块 comic_read_index.lua"
grep -q 'xread_comic_read.json' "$(xread_src data/comic_read_index)" \
    || fail "本地话号文件路径不对"
grep -q 'extend_global_protect' "$(xread_src feature/cache/comic_open)" \
    || fail "trimComicCache 未把全局所有书的窗口并入 protect"
grep -q 'recentIndexByStem' "$(xread_src cache/comic_cache)" \
    || fail "缺磁盘包名反推话号的兜底实现"
grep -q 'ComicReadIndex.set' "$(xread_src feature/cache/comic_open)" \
    || fail "开书落点未写本地话号"
# 关书/预取落盘由 compute_trim 内聚写入（三处共用一个入口），不再在 close.lua 单写。
# 0.7.15：话号写入从 compute_trim 上移到 trimComicCache 入口（节流会跳过 compute_trim，
# 而话号是全局保护的前提，不能被节流吞掉）—— 断言改为「入口处必写」。
# 0.7.16：节流外壳已下沉为模块级 trim_comic_cache(P, C)，话号写入随之改成
# P.ReadIndex.set(P.BOOK_DIR, …) —— 位置换了，语义没变：入口处必写、且不能被节流吞掉。
grep -q 'P.ReadIndex.set(P.BOOK_DIR, stem, reading)' "$(xread_src feature/cache/comic_open)" \
    || fail "关书/回收时未内聚写入本地话号"

# 0.7.12 方案 A：往前只预取 1 话，与保护窗口 reading-1 对齐。
# 补 2 话时 start_index-2 是窗口外散落包，靠 comic_keep_issues 留在盘上，
# 目录灰底比窗口多亮一格，就是真机「第353话1先灰、第353话2后灰」的来源。
grep -q 'math.min(1, start_index - 1)' "$(xread_src feature/cache/comic_open)" \
    || fail "开书往前预取未按 1 话对齐保护窗口（灰底会多亮一格）"
grep -q 'math.min(2, start_index - 1)' "$(xread_src feature/cache/comic_open)" \
    && fail "开书往前又回退成 2 话（窗口外散落包会让目录灰底乱跳）"
grep -q 'local c_back = 1' "$(xread_src session/prefetch)" \
    || fail "按页预取往前边界未按 1 话对齐保护窗口"

case_finish
