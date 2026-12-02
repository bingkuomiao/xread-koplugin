#!/bin/bash
# 0.6.149 回归套件：单元测试 + 模拟器端到端（两趟：冷开书 / 热重开）
# 用法：bash tests/regression_06149.sh [--no-sim]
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
  python3 "$ROOT/hook17.py" >/dev/null
}

# ---------- 1. 单元测试 ----------
cd "$KR/lib/koreader" || exit 1
for t in chapter_cache_test gc_test defect_06148_test; do
  if ./luajit "$SRC/tests/cache/$t.lua" > "$OUT/$t.log" 2>&1; then
    ok "unit:$t"
  else
    bad "unit:$t"; tail -5 "$OUT/$t.log"
  fi
done

# ---------- 2. 语法 ----------
if bash "$ROOT/syntax_check.sh" | grep -q ALL_LUA_SYNTAX_OK; then ok "syntax"; else bad "syntax"; fi

if [ "${1:-}" = "--no-sim" ]; then
  echo "SUMMARY pass=$pass fail=$fail"; exit $((fail>0))
fi

# ---------- 3. 模拟器：两趟 ----------
run_pass() {
  local tag="$1" jump="$2" close="$3" expect="$4"
  pkill -9 -f 'luajit' 2>/dev/null; pkill -9 -f 'Xvfb' 2>/dev/null; sleep 1
  deploy
  rm -f /tmp/xread_autotest_once /tmp/xread_flow_once
  rm -f /tmp/.X99-lock /tmp/.X11-unix/X99
  Xvfb :99 -screen 0 1072x1448x24 -nolisten tcp >/tmp/xvfb.log 2>&1 &
  sleep 2
  cd "$KR" || return 1
  export EMULATE_READER_W=1072 EMULATE_READER_H=1448 EMULATE_READER_DPI=300
  export LIBGL_ALWAYS_SOFTWARE=1 SDL_VIDEODRIVER=x11
  XRCHECK=1 XRCHECK_AFTER=16 XRCHECK_JUMP=$jump XRCHECK_CLOSE=$close \
    XRCHECK_EXPECT_INDEX=$expect XRCHECK_CATALOG=1 \
    XREAD_AUTOTEST=open XREAD_AUTOTEST_BOOK=三国 XREAD_AUTOTEST_ONCE=1 \
    ./lib/koreader/koreader.sh /root > "$OUT/$tag.log" 2>&1 &
  sleep 52
  import -window root "$OUT/$tag.png" 2>/dev/null
  grep -F '[XRCHECK]' "$OUT/$tag.log" | sed "s/^/[XRCHECK] /"
}

echo "--- pass 1: 冷开书（清空章节缓存）"
rm -rf /root/.config/koreader/xread_books/chapters
cleared=true
if [ -d /root/.config/koreader/xread_books/chapters ]; then cleared=false; fi
[ "$cleared" = true ] && ok "cache_cleared" || bad "cache_cleared"

run_pass cold 421 1 421 > "$OUT/cold.checks"
cat "$OUT/cold.checks"
if grep -q 'FAIL' "$OUT/cold.checks"; then bad "sim:cold"; else ok "sim:cold"; fi
if grep -q 'open_html.*src=network' "$OUT/cold.log"; then ok "sim:cold.src_network"; else bad "sim:cold.src_network"; fi
if grep -q '\[XRCHECK\] jump421.footer=PASS' "$OUT/cold.checks"; then ok "sim:cold.footer"; else bad "sim:cold.footer"; fi
if grep -q '\[XRCHECK\] jump421.toolbar_no=PASS' "$OUT/cold.checks"; then ok "sim:cold.toolbar_no"; else bad "sim:cold.toolbar_no"; fi
if grep -q '\[XRCHECK\] close.cache_kept=PASS' "$OUT/cold.checks"; then ok "sim:cold.cache_kept"; else bad "sim:cold.cache_kept"; fi

echo "--- pass 2: 热重开（应命中本地缓存）"
run_pass warm 421 0 421 > "$OUT/warm.checks"
cat "$OUT/warm.checks"
if grep -q 'open_html.*src=cache' "$OUT/warm.log"; then ok "sim:warm.src_cache"; else bad "sim:warm.src_cache"; fi
if grep -q '\[XRCHECK\] jump421.cache_text=PASS' "$OUT/warm.checks"; then ok "sim:warm.cache_text"; else bad "sim:warm.cache_text"; fi

# 报错扫描
for tag in cold warm; do
  if grep -iE 'traceback|attempt to index|attempt to call' "$OUT/$tag.log" >/dev/null; then
    bad "sim:$tag.no_lua_error"
  else
    ok "sim:$tag.no_lua_error"
  fi
done

pkill -9 -f 'luajit' 2>/dev/null; pkill -9 -f 'Xvfb' 2>/dev/null
echo "SUMMARY pass=$pass fail=$fail"
[ $fail -eq 0 ]
