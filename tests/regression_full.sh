#!/bin/bash
# 完整回归：单元测试 + 模拟器端到端（目录/翻页/跳章/进度/书架/缓存命中）
# 用法：bash tests/regression_full.sh
set -u
ROOT=/mnt/d/xread-dev/work-06142
SRC=$ROOT/xread-src
KR=/opt/koreader
PLUGIN=$KR/lib/koreader/plugins/xread.koplugin
OUT=$ROOT/regress
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "PASS  $1"; }
bad() { fail=$((fail+1)); echo "FAIL  $1"; }
mkdir -p "$OUT"

deploy() {
  rm -rf "$PLUGIN"
  cp -r "$SRC/xread.koplugin" "$PLUGIN"
  python3 "$ROOT/hook18.py" >/dev/null
}

# ---------- 1. 单元测试（模块级） ----------
cd "$KR/lib/koreader" || exit 1
for t in chapter_cache_test gc_test defect_06148_test defect_06150_test defect_06151_test; do
  if ./luajit "$SRC/tests/cache/$t.lua" > "$OUT/$t.log" 2>&1; then ok "unit:$t"; else bad "unit:$t"; fi
done
if bash "$ROOT/syntax_check.sh" | grep -q ALL_LUA_SYNTAX_OK; then ok "syntax"; else bad "syntax"; fi

# ---------- 2. 模拟器：冷开书全流程 ----------
pkill -9 -f 'luajit' 2>/dev/null; pkill -9 -f 'Xvfb' 2>/dev/null; sleep 1
rm -rf /root/.config/koreader/xread_books/chapters
deploy
rm -f /tmp/xread_autotest_once /tmp/xread_flow_once
rm -f /tmp/.X99-lock /tmp/.X11-unix/X99
Xvfb :99 -screen 0 1072x1448x24 -nolisten tcp >/tmp/xvfb.log 2>&1 &
sleep 2
cd "$KR" || exit 1
export EMULATE_READER_W=1072 EMULATE_READER_H=1448 EMULATE_READER_DPI=300
export LIBGL_ALWAYS_SOFTWARE=1 SDL_VIDEODRIVER=x11
XRFLOW=1 XREAD_AUTOTEST=open XREAD_AUTOTEST_BOOK=三国 XREAD_AUTOTEST_ONCE=1 \
  ./lib/koreader/koreader.sh /root > "$OUT/flow.log" 2>&1 &
sleep 108
import -window root "$OUT/flow.png" 2>/dev/null
grep -F '[XRCHECK]' "$OUT/flow.log" | sed 's/^\[XRCHECK\] //' | tee "$OUT/flow.checks"
while read -r line; do
  case "$line" in
    *FAIL*) bad "sim:$line" ;;
    *PASS*) ok "sim:${line%% *}" ;;
    *) ;;
  esac
done < "$OUT/flow.checks"

# 日志锚点：冷启动必须联网取正文
grep -q 'open_html.*src=network' "$OUT/flow.log" && ok "sim:cold.src_network" || bad "sim:cold.src_network"
grep -q 'close_book_to_shelf done' "$OUT/flow.log" && ok "sim:shelf.open" || bad "sim:shelf.open"

# ---------- 3. 模拟器：热重开（缓存命中） ----------
pkill -9 -f 'luajit' 2>/dev/null; pkill -9 -f 'Xvfb' 2>/dev/null; sleep 1
deploy
rm -f /tmp/xread_autotest_once /tmp/xread_flow_once
rm -f /tmp/.X99-lock /tmp/.X11-unix/X99
Xvfb :99 -screen 0 1072x1448x24 -nolisten tcp >/tmp/xvfb.log 2>&1 &
sleep 2
cd "$KR" || exit 1
XREAD_AUTOTEST=open XREAD_AUTOTEST_BOOK=三国 XREAD_AUTOTEST_ONCE=1 \
  ./lib/koreader/koreader.sh /root > "$OUT/warm.log" 2>&1 &
sleep 40
import -window root "$OUT/warm.png" 2>/dev/null
grep -q 'open_html.*src=cache' "$OUT/warm.log" && ok "sim:warm.src_cache" || bad "sim:warm.src_cache"

# ---------- 4. 报错扫描 ----------
for tag in flow warm; do
  if grep -iE 'traceback|attempt to index|attempt to call' "$OUT/$tag.log" >/dev/null; then
    bad "sim:$tag.no_lua_error"
  else
    ok "sim:$tag.no_lua_error"
  fi
done

pkill -9 -f 'luajit' 2>/dev/null; pkill -9 -f 'Xvfb' 2>/dev/null
echo "SUMMARY pass=$pass fail=$fail"
[ $fail -eq 0 ]
