#!/bin/bash
# TC-67 首页局部刷新不得整表替换 opts（0.6.293）
#
# 背景：用户从 0.6.288/289 起看到首页标题变成外部视觉层的品牌名、账号变「未登录」、
#   书架变"书架还是空的"。不是代码被污染，是 0.6.289 把「本地阅读」统计改成
#   上屏后 0.15s 再算，算完调用 hv:update({local_stats=...}, "content")；
#   而 HomeWidget:update 原来是 self.opts = opts（整表替换），补丁一进来
#   title / account_name / shelf_books / hero 全被丢掉，_rebuild() 回落到默认值。
# 判据（静态契约）：
#   1) HomeWidget:update 里有浅合并（for k, v in pairs(base/opts)），不再直接 self.opts = opts；
#   2) 保留 opts 为空时的兜底 self.opts = self.opts or {}；
#   3) 首页标题兜底不再是外部视觉层的品牌名。
CASE_ID="67_home_update_merge"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-67 首页 update 浅合并与标题兜底"

out=$(python3 - "$PLUGIN_SRC" <<'PY'
import re, sys, io

root = sys.argv[1]
hv = io.open(str(__import__("xread_contract").resolve_path("home/home_view", root)), encoding="utf-8").read()
ly = io.open(str(__import__("xread_contract").resolve_path("home/layout", root)), encoding="utf-8").read()
hs = io.open(str(__import__("xread_contract").resolve_path("home/home_screen", root)), encoding="utf-8").read()

# 历史品牌名用转义写，避免本用例自身把该字面量带回仓库
BANNED_TITLE = "\u89c5\u9605"

def bad(msg):
    print("FAIL " + msg)
    sys.exit(0)

m = re.search(r"function HomeWidget:update\(opts, refresh_kind[^)]*\)(.*?)\nend\n", hv, re.S)
if not m:
    bad("找不到 HomeWidget:update")
body = m.group(1)
if re.search(r"^\s*self\.opts\s*=\s*opts\s+or\s+self\.opts", body, re.M):
    bad("HomeWidget:update 仍是整表替换（局部刷新会丢 title/account_name/shelf_books）")
if "for k, v in pairs(base) do merged[k] = v end" not in body:
    bad("HomeWidget:update 缺少 base 拷贝（浅合并不完整）")
if "for k, v in pairs(opts) do merged[k] = v end" not in body:
    bad("HomeWidget:update 缺少补丁覆盖（浅合并不完整）")
if "self.opts = opts or self.opts or {}" in hv:
    bad("home_view 中仍有整表替换的旧写法")
if BANNED_TITLE in ly:
    bad("layout.lua 标题兜底仍是外部视觉层品牌名（opts 丢字段时会露出另一套品牌名）")
if 'self.opts.title or "阅读X"' not in ly:
    bad("layout.lua 标题兜底不是「阅读X」")

# 0.7.43：周统计回填必须走 updateDashboard 单卡原位替换，不能 hv:update 重建整页。
if 'hv:updateDashboard({ local_stats = stats })' not in hs:
    bad("home_screen 周统计回填未走 updateDashboard（会重建整页）")
if hs.find('hv:updateDashboard({ local_stats = stats })') > hs.find('hv:update({ local_stats = stats }, "content")'):
    bad("home_screen 周统计回填仍优先走整页重建")

# 0.7.59：周统计整库扫描必须走空闲调度，不能再固定上屏后 0.15s 压主线程；静默排序重排收口到同一入口。
fh = io.open(str(__import__("xread_contract").resolve_path("feature/home_sync", root)), encoding="utf-8").read()
if 'self._scheduleIdle("home.week_stats"' not in hs:
    bad("home_screen 周统计扫描未走空闲调度（会压在首页点击窗口上）")
if 'Timer.after(Timer.key_for(self, "home.week_stats")' in hs:
    bad("home_screen 周统计扫描仍用固定 Timer.after")
if 'scheduleOrderIdle' not in fh or 'max_wait = 30' not in fh:
    bad("feature_home 静默排序重排未收口到 scheduleOrderIdle")

print("OK update 浅合并、统计卡原位刷新、标题兜底为阅读X、周统计空闲调度")
PY
)

log "  $out"
case "$out" in
    OK*) : ;;
    *)   fail "${out#FAIL }" ;;
esac

case_finish
