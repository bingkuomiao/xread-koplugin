#!/bin/bash
# TC-72 异步书架操作 nil 后端守卫（0.6.210 回归）
# 背景：搜书加入书架、换源保存书籍等回调依赖 self.client；断连/热更瞬间可能为 nil。
# 断言：这些调用都在 pcall 内，后台任务错误由 runQuiet 统一收口。
CASE_ID="72_async_client_nil_guard"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-72 异步书架操作 nil 后端守卫"

HOME_SRC="$(xread_src feature/feature_home)"
QUICK_SRC=$(mktemp)
cat "$(xread_src feature/feature_quick_actions)" "$PLUGIN_SRC"/xread/quick/*.lua > "$QUICK_SRC"
BACK_SRC="$(xread_src net/backend)"
for f in "$HOME_SRC" "$QUICK_SRC" "$BACK_SRC"; do
    [ -f "$f" ] || fail "缺少源码: $f"
done

python3 - "$HOME_SRC" "$QUICK_SRC" "$BACK_SRC" <<'PY'
import sys
home, quick, backend = sys.argv[1:4]

def read(p):
    return open(p, encoding="utf-8").read()

h = read(home)
q = read(quick)
b = read(backend)

cases = [
    # 0.7.58：搜书加入书架已从单本 saveBook 改为批量 upsert；换源保留书架位置走 setBookSource。
    (h, "return c:batchBooks({ r }, \"upsert\")", "搜书加入书架 batchBooks"),
    (q, "function() return c:setBookSource(old_url, new_url, src_url) end", "换源后原位更新书源"),
]
for text, call, label in cases:
    pos = text.find(call)
    if pos < 0:
        print(f"FAIL: 找不到 {label}")
        sys.exit(1)
    # 0.6.259：Err.safe("域", "op", nil, function() ... ) 前缀比 pcall 长得多，
    # 原来 80 字符窗口会把合法守卫判成没有守卫
    ctx = text[max(0, pos - 200):pos + len(call) + 20]
    if "pcall(function()" not in ctx and "Err.safe(" not in ctx and "clientTask(" not in ctx:
        print(f"FAIL: {label} 没有异常守卫")
        sys.exit(1)

if "Err.safe(\"net\", \"quick.save_book\"" not in q or "save_book_failed err=%s" not in q:
    print("FAIL: 换源 setBookSource 未保留失败原因")
    sys.exit(1)

if "function api.runQuiet(self, fn)" not in b:
    print("FAIL: runQuiet 不存在")
    sys.exit(1)
ctx = b[b.find("function api.runQuiet(self, fn)"):][:900]
# 0.6.259：裸 pcall 已收口成 Safe.safe；关键是不能把 E 号当消息弹给用户
if "pcall(fn)" not in ctx and "Safe.safe(fn)" not in ctx:
    print("FAIL: runQuiet 没有异常守卫")
    sys.exit(1)
if "err_text" not in ctx:
    print("FAIL: runQuiet 失败弹窗会把 E 号当消息（缺 err_text 原文）")
    sys.exit(1)
if "ProgressToast.close()" not in ctx:
    print("FAIL: runQuiet 异常时没有关闭进度卡")
    sys.exit(1)
print("async_client_nil_guard=1")
PY
[ "$?" -eq 0 ] || fail "异步书架 nil 守卫未通过"

case_finish
