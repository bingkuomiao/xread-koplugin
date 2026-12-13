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
    grep -q 'require("xread.data.json_cache")' "xread/$f.lua" \
        || fail "$f.lua 未接入 json_cache 基类"
done

sum=$(wc -l xread/chapter_cache.lua xread/meta_cache.lua xread/comic_cache.lua xread/cover_cache.lua | awk '/total/{print $1}')
log "  cache lines sum=$sum (baseline 1666, target <=1535)"
# 0.6.289：meta_cache 新增 peekChapters（内存目录快照）+ _memoChapters，
# 首页「最新章节」不再为一行字读盘解 JSON；上限按 1520 -> 1535 微调。
[ "$sum" -le 1535 ] || fail "四套缓存合计 $sum 行，超过放宽后的上限 1535（baseline 1666）"

grep -q 'local function uniqSuffix' xread/meta_cache.lua && fail "meta_cache 仍保留本地 uniqSuffix"
grep -q 'local function purgeDirDeep' xread/chapter_cache.lua && fail "chapter_cache 仍保留本地 purgeDirDeep"

case_finish
