#!/bin/bash
# 漫画路径回归（0.6.150：D7 异步首包 / D8 预取队列与子进程回收 / D13 缓存计数与「话」文案）
# 用法：bash tests/regression_comic.sh [/path/to/xread.koplugin]   缺省用源码树
set -u
ROOT=/mnt/d/xread-dev/work-06142
SRC=${1:-$ROOT/xread-src/xread.koplugin}
KR=/opt/koreader
PLUGIN=$KR/lib/koreader/plugins/xread.koplugin
OUT=$ROOT/regress_comic
BOOK=妖神记
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "PASS  $1"; }
bad() { fail=$((fail+1)); echo "FAIL  $1"; }
mkdir -p "$OUT"

deploy() {
  rm -rf "$PLUGIN"
  cp -r "$SRC" "$PLUGIN"
  python3 "$ROOT/hook18.py" >/dev/null
  python3 "$ROOT/hook20.py" >/dev/null
}

start_x() {
  pkill -9 -f 'luajit' 2>/dev/null; pkill -9 -f 'Xvfb' 2>/dev/null; sleep 1
  rm -f /tmp/.X99-lock /tmp/.X11-unix/X99 /tmp/xread_autotest_once /tmp/xread_flow_once
  Xvfb :99 -screen 0 1072x1448x24 -nolisten tcp >/tmp/xvfb.log 2>&1 &
  sleep 2
  cd "$KR" || exit 1
  export EMULATE_READER_W=1072 EMULATE_READER_H=1448 EMULATE_READER_DPI=300
  export LIBGL_ALWAYS_SOFTWARE=1 SDL_VIDEODRIVER=x11
}

# ---------- 1. 冷跑：本地没有任何漫画包 ----------
pkill -9 -f 'luajit' 2>/dev/null
for f in /root/.config/koreader/xread_books/*.cbz*; do [ -e "$f" ] && rm -f "$f"; done
deploy
start_x
XREAD_COMIC_CHECK=1 XREAD_AUTOTEST=open XREAD_AUTOTEST_BOOK=$BOOK XREAD_AUTOTEST_ONCE=1 \
  ./lib/koreader/koreader.sh /root > "$OUT/cold.log" 2>&1 &
sleep 110
grep -F '[XRCOMIC]' "$OUT/cold.log" | tee "$OUT/cold.probe"
grep -F '[XRCHECK]' "$OUT/cold.log" | sed 's/^\[XRCHECK\] //' | tee "$OUT/cold.checks" >/dev/null
while read -r line; do
  case "$line" in *FAIL*) bad "sim:$line" ;; esac
done < "$OUT/cold.checks"

grep -q '\[comic_open\] begin' "$OUT/cold.log" && ok "comic.cold.begin" || bad "comic.cold.begin"
grep -q '\[comic_open\] async fork pid=' "$OUT/cold.log" && ok "comic.cold.async_fork(D7)" || bad "comic.cold.async_fork(D7)"
grep -q '\[comic_open\] async done' "$OUT/cold.log" && ok "comic.cold.async_done(D7)" || bad "comic.cold.async_done(D7)"
grep -q '\[comic_pack\] image_phase_start' "$OUT/cold.log" && ok "comic.cold.budget_image_phase(D7)" || bad "comic.cold.budget_image_phase(D7)"
grep -q '\[comic_open\] layout=' "$OUT/cold.log" && ok "comic.cold.opened" || bad "comic.cold.opened"
grep -q '\[comic_prefetch\] begin' "$OUT/cold.log" && ok "comic.cold.prefetch_start(D8)" || bad "comic.cold.prefetch_start(D8)"
n=$(grep -c '\[comic_prefetch\] chunk i=' "$OUT/cold.log")
if [ "$n" -ge 2 ]; then ok "comic.cold.prefetch_chunks=$n(D8)"; else bad "comic.cold.prefetch_chunks=$n want>=2(D8)"; fi
grep -q '\[comic_prefetch\] done' "$OUT/cold.log" && ok "comic.cold.prefetch_done(D8)" || bad "comic.cold.prefetch_done(D8)"
cancel=$(grep -F '[XRCOMIC] cancel' "$OUT/cold.log" | tail -1)
case "$cancel" in
  *gone=true*part_left=false*) ok "comic.cold.cancel_reap(D8)" ;;
  *) bad "comic.cold.cancel_reap(D8) $cancel" ;;
esac
dc=$(grep -F '[XRCOMIC] dircancel' "$OUT/cold.log" | tail -1)
case "$dc" in
  *inflight=1*cancelled=1*after=0*gone=true*) ok "comic.cold.dir_cancel(D20)" ;;
  *) bad "comic.cold.dir_cancel(D20) $dc" ;;
esac
grep -q '\[prefetch_dir\] cancel' "$OUT/cold.log" && ok "comic.cold.dir_cancel_log(D20)" || bad "comic.cold.dir_cancel_log(D20)"
hint=$(grep -F '[XRCOMIC] t40' "$OUT/cold.log" | tail -1)
case "$hint" in *hint=*话*) ok "comic.cold.hint_unit_hua(D13)" ;; *) bad "comic.cold.hint_unit_hua(D13) $hint" ;; esac
cnt=$(echo "$hint" | sed -n 's/.*count=\([0-9]*\).*/\1/p')
if [ -n "$cnt" ] && [ "$cnt" -ge 1 ]; then ok "comic.cold.count=$cnt(D13)"; else bad "comic.cold.count(D13) $hint"; fi
grep -qiE 'traceback|attempt to index|attempt to call' "$OUT/cold.log" && bad "comic.cold.no_lua_error" || ok "comic.cold.no_lua_error"

# ---------- 2. 热跑：包已在磁盘 ----------
pkill -9 -f 'luajit' 2>/dev/null; pkill -9 -f 'Xvfb' 2>/dev/null; sleep 1
deploy
start_x
XREAD_COMIC_CHECK=1 XREAD_AUTOTEST=open XREAD_AUTOTEST_BOOK=$BOOK XREAD_AUTOTEST_ONCE=1 \
  ./lib/koreader/koreader.sh /root > "$OUT/warm.log" 2>&1 &
sleep 50
grep -F '[XRCOMIC]' "$OUT/warm.log" | tee "$OUT/warm.probe"
grep -q '\[comic_open\] begin' "$OUT/warm.log" && ok "comic.warm.begin" || bad "comic.warm.begin"
grep -q '\[comic_open\] hit=local skip_download' "$OUT/warm.log" && ok "comic.warm.local_pack" || bad "comic.warm.local_pack"
grep -q '\[comic_open\] layout=' "$OUT/warm.log" && ok "comic.warm.opened" || bad "comic.warm.opened"
grep -q '\[comic_prefetch\] begin' "$OUT/warm.log" && ok "comic.warm.prefetch_start(D8)" || bad "comic.warm.prefetch_start(D8)"
grep -qiE 'traceback|attempt to index|attempt to call' "$OUT/warm.log" && bad "comic.warm.no_lua_error" || ok "comic.warm.no_lua_error"

pkill -9 -f 'luajit' 2>/dev/null; pkill -9 -f 'Xvfb' 2>/dev/null
echo "SUMMARY pass=$pass fail=$fail"
[ $fail -eq 0 ]
