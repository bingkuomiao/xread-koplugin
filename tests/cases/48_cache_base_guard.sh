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

[ -f xread/data/json_cache.lua ] || fail "缺少 xread/data/json_cache.lua"

for f in chapter_cache meta_cache comic_cache cover_cache; do
    # 0.7.0：四套缓存搬进 xread/cache/，路径跟着走
    grep -q 'require("xread.data.json_cache")' "xread/cache/$f.lua" \
        || fail "$f.lua 未接入 json_cache 基类"
done

sum=$(wc -l xread/cache/chapter_cache.lua xread/cache/meta_cache.lua xread/cache/comic_cache.lua xread/cache/cover_cache.lua | awk '/total/{print $1}')
log "  cache lines sum=$sum (baseline 1666, target <=1550)"
# 0.6.289：meta_cache 新增 peekChapters（内存目录快照）+ _memoChapters，
# 首页「最新章节」不再为一行字读盘解 JSON；上限按 1520 -> 1535 微调。
# 0.6.298/299：chapter_cache 加 detachNotify（子进程写片前摘 onPut）+ 无头分片不算命中，
# 两段共 +6 行，上限放到 1550。仍是「不许回到 1666」。
[ "$sum" -le 1550 ] || fail "四套缓存合计 $sum 行，超过放宽后的上限 1550（baseline 1666）"

grep -q 'local function uniqSuffix' xread/cache/meta_cache.lua && fail "meta_cache 仍保留本地 uniqSuffix"
grep -q 'local function purgeDirDeep' xread/cache/chapter_cache.lua && fail "chapter_cache 仍保留本地 purgeDirDeep"

# 0.7.7：目录页封面必须能复用书架已下好的任意尺寸封面。0.7.5 实测《晋时归》
# 书架有图、目录却「无封面」——catalog 只按精确尺寸 pathFor + 手扫 12 尺寸，
# 没走 bestPathFor 的 anyPathFor 兜底。锁住目录页改用 bestPathFor。
grep -q 'cover_cache:bestPathFor' xread/host/catalog.lua \
    || fail "目录页未用 bestPathFor（书架有图目录却显示无封面）"

# 0.7.7：漫画额度回收必须同时 pin「正在阅读的话」(SHARED.index)。0.7.5 实测
# 预取落到 i=6 那次 trim 删掉正在 switch 打开的第 9 话包，导致闪文件管理器 +
# 目录缓存态乱跳。锁住 trimBook 接受 extra_protect 且 trimGlobal 优先保护阅读话。
grep -q 'extra_protect' xread/cache/comic_cache.lua \
    || fail "comic_cache.trimBook 不支持额外保护话号（可能删掉正在读的话）"
grep -q 'not pinned\[it.index\]' xread/cache/comic_cache.lua \
    || fail "trimBook 超额度回收没有跳过 pinned 话（可能删掉正在读的话）"
grep -q 'SHARED.index' xread/feature/cache/comic_open.lua \
    || fail "trimComicCache 未把当前阅读话 SHARED.index 纳入保护"

case_finish
