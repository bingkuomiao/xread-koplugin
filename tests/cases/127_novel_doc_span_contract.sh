#!/bin/bash
# TC-127 小说续章「读过的章不再出现」（0.6.237）
# 背景：本地 TXT 一次拼多章进一份 html，而 doc_first/doc_last 只记起点批次。
# 后台补章把同一份文件追加变长后，账本仍停在起点；旧代码续章用 doc_last+1，
# 于是重开一份「本文件里已经有的章」，用户看到读过的章节又走一遍，
# 页脚 first/last 也与屏上文档对不上（正文第534章、页尾第533章）。
# 验收（静态钉住三条实现，防止回退）：
#   ① 账本能从屏上文档自己的 TOC 校正（docSpanFromToc 导出 + 三处调用）；
#   ② 续章起点取 max(doc_last, 屏上当前章)；
#   ③ 页脚 chapter 判定用 document:getCurrentPage()，不用会滞后的 footer.pageno。
CASE_ID="127_novel_doc_span_contract"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-127 续章账本校正契约"

SRC="$PLUGIN_SRC"
QA_SRC=$(mktemp)
cat "$(xread_src feature/feature_quick_actions)" "$SRC"/xread/quick/*.lua > "$QA_SRC"
[ -d "$SRC" ] || fail "源码目录不存在: $SRC"

[ "$(grep -c 'docSpanFromToc' "$(xread_src core/local_util)")" -ge 2 ] \
    || fail "local_util 没有 docSpanFromToc 实现"
grep -q 'M.docSpanFromToc = docSpanFromToc' "$(xread_src core/local_util)" \
    || fail "docSpanFromToc 未导出"
[ "$(grep -c '_syncDocSpanFromToc(self)' "$QA_SRC")" -ge 3 ] \
    || fail "_syncDocSpanFromToc 调用点不足（应在刷新/就绪/落点三处）"
grep -q 'local last_ch = math.max(tonumber(SHARED.session:get("doc_last")) or 0, tonumber(SHARED.session:get("index")) or 0)' \
    "$QA_SRC" || fail "续章起点没有取 max(doc_last, 当前章)"
grep -q 'document:getCurrentPage()' "$QA_SRC" \
    || fail "页脚章节判定没有改用 document:getCurrentPage()"
# 版本闸：0.6.237 起才允许这套实现
ver=$(sed -n 's/.*version = "\([0-9.]*\)".*/\1/p' "$(xread_src _meta)" | head -1)
# 0.6.280 起改成数值比较，避免每出一版都要回来补白名单
ver_ok=$(python3 -c "import sys; v=sys.argv[1].split('.'); print(1 if tuple(int(x) for x in v) >= (0,6,237) else 0)" "$ver" 2>/dev/null)
[ "$ver_ok" = "1" ] || fail "版本号低于 0.6.237（实际 $ver）"
log "  版本 $ver，三条实现均在位"
case_finish
