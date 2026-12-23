#!/bin/bash
# TC-142 0.6.272 三条整改契约
# 覆盖：#1 本地书架底部箭头环形回首页、#2 漫画冷开立刻上牌 + 开书窗口不刷首页、
#      #3 简介为空的书写回缓存 + 首页卡片补刷。
CASE_ID="142_272_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-142 0.6.272 三条整改契约"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel):
    if rel.endswith("feature_quick_actions.lua"):
        qdir = __import__("xread_contract").resolve_path("xread/quick", root)
        return (__import__("xread_contract").read_text(rel, root) + "\n"
                + "\n".join(p.read_text(encoding="utf-8") for p in sorted(qdir.glob("*.lua"))))
    return __import__("xread_contract").read_text(rel, root)

meta = read("_meta.lua")
ver = meta.split('version = "')[1].split('"')[0]
assert tuple(int(x) for x in ver.split(".")) >= (0, 6, 272), f"版本号低于 0.6.272：{ver}"

# --- #1 本地书架底部箭头也要能回首页 ---
quick = read("xread/feature/feature_quick_actions.lua")
start = quick.index('_local_back = function()')
block = quick[start:start + 4000]
assert "MiuiShelf.show{" in block, "本地书架分支没找到 MiuiShelf.show"
assert "on_swipe_back" in block, "本地书架没传 on_swipe_back（底部 ‹ › 回不了首页）"
assert "on_back" in block, "本地书架 on_back 丢了"

shelf = read("xread/uikit/full_shelf_view.lua")
assert "function GridShelfWidget:_go_home()" in shelf
assert "self.opts.on_swipe_back" in shelf, "full_shelf_view 不再按 on_swipe_back 决定箭头行为"

# --- #2 漫画冷开立刻上牌 + 开书窗口不刷首页 ---
main = read("main.lua")
# 0.6.287：openBook / _cancelOpenBook 已搬进 xread/session/open_book.lua
ob_src = read("xread/session/open_book.lua")
ob = ob_src.index("api.openBook = function(self, book, opts)")
# _cancelOpenBook 在 openBook 之前，不能用它当右边界；取 openBook 之后的下一个方法定义
nxt = ob_src.find("\napi.", ob)
ob_body = ob_src[ob:nxt if nxt > 0 else len(ob_src)]
assert "ComicPlate.show{" in ob_body, "openBook 没有在点下去时就上漫画加载牌"
assert "isComic(book) and not cached_first" in ob_body, "立即上牌的前置条件丢了"
assert "ComicPlate.close" in ob_src[ob_src.index("api._cancelOpenBook = function(self)"):][:600], \
    "取消开书没有关掉加载牌"

ticker = read("xread/home/home_ticker.lua")
assert "self._opening_book" in ticker, "首页心跳没有在开书窗口内停画"

plate = read("xread/reader/comic_plate.lua")
assert "if live and live_key == key then return live end" in plate, \
    "加载牌同 key 复用逻辑丢了（会白牌闪两下）"

# --- #3 简介兜底 ---
bi = read("xread/book/book_intro.lua")
for need in ("function M.ensure(", "function M.clean(", "function M.pickChapter(",
             "updateShelfIntro", "getBookInfo"):
    assert need in bi, f"book_intro 缺少 {need}"

cache = read("xread/cache/meta_cache.lua")
assert "function MetaCache:updateShelfIntro(" in cache, "meta_cache 没加 updateShelfIntro"

client = read("xread/net/client.lua")
assert "function Client:getBookInfo(" in client, "client 没加 getBookInfo"

# 0.6.281：首页 hero 抽到 miui/hero_info.lua，简介补全的 require 随之下沉，
# main.lua 里那份成了死引用（0.6.284 已清），断言改指真正使用的地方。
assert 'local BookIntro = require("xread.book.book_intro")' in read("xread/home/hero_info.lua"), \
    "hero_info 没有引入 book_intro"
hero = read("xread/home/hero_info.lua")
hero = hero[:6000]
assert "BookIntro.ensure(" in hero, "首页 hero 没有在简介为空时发起补全"
# 0.6.287：hero_info 里原本直呼 MiuiHome 却没 require（真机上是个 nil 崩溃），
# 改成按下即取的同模块调用；断言跟着认新写法。
assert 'require("xread.home.home_view").update_hero(hero2)' in hero, "补到简介后没有刷「最近阅读」卡"

print("contracts OK: 1/2/3 三条均已落地")
PY

[ $? -eq 0 ] || fail "0.6.272 契约不满足"

case_finish
