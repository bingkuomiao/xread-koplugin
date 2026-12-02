#!/bin/bash
# 包级回归：直接解压安装包 → 部署 → 单元 + 冷/热两趟端到端
# 用法：bash tests/regression_pkg.sh /mnt/d/.../xread.koplugin_v0.6.149_xxx.zip
set -u
ROOT=/mnt/d/xread-dev/work-06142
SRC=$ROOT/xread-src
KR=/opt/koreader
PLUGIN=$KR/lib/koreader/plugins/xread.koplugin
OUT=$ROOT/regress_pkg
PKG=${1:-}
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "PASS  $1"; }
bad() { fail=$((fail+1)); echo "FAIL  $1"; }
mkdir -p "$OUT"
[ -f "$PKG" ] || { echo "NO_PACKAGE $PKG"; exit 2; }

# ---------- 1. 包内容检查 ----------
rm -rf /tmp/pkgcheck; mkdir -p /tmp/pkgcheck
python3 -c 'import sys,zipfile; zipfile.ZipFile(sys.argv[1]).extractall("/tmp/pkgcheck")' "$PKG"
n=$(find /tmp/pkgcheck/xread.koplugin -type f | wc -l | tr -d ' ')
[ "$n" = "138" ] && ok "pkg.files=$n" || bad "pkg.files=$n want=138"
grep -q 'version = "0.6.151"' /tmp/pkgcheck/xread.koplugin/_meta.lua && ok "pkg.version" || bad "pkg.version"
[ -f /tmp/pkgcheck/xread.koplugin/main.lua ] && ok "pkg.main" || bad "pkg.main"
grep -q '_landingAtChapterStart' /tmp/pkgcheck/xread.koplugin/main.lua \
  && grep -q '_landingAtChapterStart' /tmp/pkgcheck/xread.koplugin/xread/feature_quick_actions.lua \
  && ok "pkg.has_landing_fix" || bad "pkg.has_landing_fix"
grep -q '_prefetch_tasks' /tmp/pkgcheck/xread.koplugin/main.lua && ok "pkg.has_task_table" || bad "pkg.has_task_table"
grep -q 'os.tmpname' /tmp/pkgcheck/xread.koplugin/xread/meta_cache.lua && ok "pkg.atomic_write" || bad "pkg.atomic_write"
grep -q 'readMan' /tmp/pkgcheck/xread.koplugin/xread/comic_cache.lua && ok "pkg.comic_manifest" || bad "pkg.comic_manifest"

grep -q '_comic_job' /tmp/pkgcheck/xread.koplugin/xread/feature_book_cache.lua \
  && grep -q '_cancelComicPrefetch' /tmp/pkgcheck/xread.koplugin/xread/feature_book_cache.lua \
  && ok "pkg.comic_queue(D8)" || bad "pkg.comic_queue(D8)"
grep -q 'async fork pid=' /tmp/pkgcheck/xread.koplugin/xread/feature_book_cache.lua \
  && grep -q 'image_phase_start' /tmp/pkgcheck/xread.koplugin/xread/feature_book_cache.lua \
  && ok "pkg.comic_async_open(D7)" || bad "pkg.comic_async_open(D7)"
grep -q 'comicPackPath' /tmp/pkgcheck/xread.koplugin/main.lua && ok "pkg.comic_count(D13)" || bad "pkg.comic_count(D13)"
grep -q 'hash64' /tmp/pkgcheck/xread.koplugin/xread/util.lua \
  && grep -q 'hash64(book.bookUrl' /tmp/pkgcheck/xread.koplugin/xread/chapter_cache.lua \
  && ok "pkg.hash64(D19)" || bad "pkg.hash64(D19)"
grep -q 'purgeDirDeep' /tmp/pkgcheck/xread.koplugin/xread/chapter_cache.lua \
  && ok "pkg.recursive_purge(D17)" || bad "pkg.recursive_purge(D17)"
grep -q '_cancelBgDirPrefetch' /tmp/pkgcheck/xread.koplugin/main.lua \
  && grep -q '_bg_dir_pids' /tmp/pkgcheck/xread.koplugin/main.lua \
  && ok "pkg.dir_prefetch_cancel(D20)" || bad "pkg.dir_prefetch_cancel(D20)"
grep -q '页面预取\|漫画预取' /tmp/pkgcheck/xread.koplugin/xread/feature_menus.lua \
  && grep -q 'comic_chapters' /tmp/pkgcheck/xread.koplugin/xread/feature_menus.lua \
  && ok "pkg.comic_settings_ui(D15)" || bad "pkg.comic_settings_ui(D15)"

# ---------- 2. 单元测试（先把包内容放进插件目录，模块 require 才找得到） ----------
rm -rf "$PLUGIN"; cp -r /tmp/pkgcheck/xread.koplugin "$PLUGIN"
cd "$KR/lib/koreader" || exit 1
for t in chapter_cache_test gc_test defect_06148_test defect_06150_test defect_06151_test; do
  if ./luajit "$SRC/tests/cache/$t.lua" > "$OUT/$t.log" 2>&1; then ok "unit:$t"; else bad "unit:$t"; fi
done

# ---------- 3. 部署「包里的」插件（不是源码树） ----------
deploy() {
  rm -rf "$PLUGIN"
  cp -r /tmp/pkgcheck/xread.koplugin "$PLUGIN"
  python3 "$ROOT/hook18.py" >/dev/null
}

# ---------- 4. 冷开书全流程 ----------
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
grep -F '[XRCHECK]' "$OUT/flow.log" | sed 's/^\[XRCHECK\] //' | tee "$OUT/flow.checks"
while read -r line; do
  case "$line" in
    *FAIL*) bad "sim:$line" ;;
    *PASS*) ok "sim:${line%% *}" ;;
    *) ;;
  esac
done < "$OUT/flow.checks"
grep -q 'open_html.*src=network' "$OUT/flow.log" && ok "sim:cold.src_network" || bad "sim:cold.src_network"
grep -q 'close_book_to_shelf done' "$OUT/flow.log" && ok "sim:shelf.open" || bad "sim:shelf.open"
grep -qiE 'traceback|attempt to index|attempt to call' "$OUT/flow.log" && bad "sim:cold.no_lua_error" || ok "sim:cold.no_lua_error"

# ---------- 5. 热重开（缓存命中） ----------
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
grep -q 'open_html.*src=cache' "$OUT/warm.log" && ok "sim:warm.src_cache" || bad "sim:warm.src_cache"
grep -qiE 'traceback|attempt to index|attempt to call' "$OUT/warm.log" && bad "sim:warm.no_lua_error" || ok "sim:warm.no_lua_error"

pkill -9 -f 'luajit' 2>/dev/null; pkill -9 -f 'Xvfb' 2>/dev/null
echo "SUMMARY pass=$pass fail=$fail"
[ $fail -eq 0 ]

