#!/bin/bash
# 字号整改的逐屏截图：同一组界面各拍一张，用于改动前后像素比对。
# 用法：bash shot_screens.sh <输出目录> [屏名 ...]
#   屏名：home hero shelf settings about more panel stats
OUT="$1"; shift
mkdir -p "$OUT"
KO=/opt/koreader

declare -A MODE_MAP=( [home]=home [hero]=home [shelf]=home [settings]=home [about]=home [more]=home [panel]=open [stats]=open )
declare -A FLOW_MAP=( [hero]=hero_title [shelf]=local_shelf [settings]=settings [about]=about [more]=more_double [panel]=panel [stats]=stats )

start_emu() {
    local mode="$1" flow="${2:-}"
    pkill -9 -f '[X]vfb' 2>/dev/null
    pkill -9 -f '[k]oreader.sh' 2>/dev/null
    pkill -9 -f '[l]uajit' 2>/dev/null
    sleep 1
    rm -f /tmp/.X99-lock /tmp/xread_autotest_once /tmp/xread_flow_once
    export DISPLAY=127.0.0.1:99
    Xvfb :99 -screen 0 1072x1448x24 -nolisten unix -listen tcp >/tmp/xread-xvfb.log 2>&1 &
    sleep 2
    cd "$KO" || exit 1
    export EMULATE_READER_W=1072 EMULATE_READER_H=1448 EMULATE_READER_DPI=300
    export LIBGL_ALWAYS_SOFTWARE=1 SDL_VIDEODRIVER=x11
    export XREAD_AUTOTEST="$mode" XREAD_AUTOTEST_ONCE=1
    if [ -n "$flow" ]; then export XREAD_AUTOTEST_FLOW="$flow"; else unset XREAD_AUTOTEST_FLOW; fi
    timeout 150 ./lib/koreader/koreader.sh /root >"$OUT/.emu-$name.log" 2>&1 &
}

wait_mark() {
    local tag="$1" limit="${2:-75}" t=0
    while [ "$t" -lt "$limit" ]; do
        grep -qF "[XREAD_AUTOTEST] $tag" "$OUT/.emu-$name.log" 2>/dev/null && return 0
        sleep 2; t=$((t+2))
    done
    echo "  WARN mark not seen: $tag"
    return 1
}

settle() {
    local prev="" same=0 t=0
    while [ "$t" -lt 14 ]; do
        sleep 2; t=$((t+2))
        timeout 15 import -window root /tmp/.stable.png 2>/dev/null
        local cur; cur=$(md5sum /tmp/.stable.png 2>/dev/null | cut -d' ' -f1)
        [ "$cur" = "$prev" ] && same=$((same+1)) || same=0
        prev="$cur"
        [ "$same" -ge 2 ] && break
    done
}

run_one() {
    name="$1"; local mode="${MODE_MAP[$name]}" flow="${FLOW_MAP[$name]}"
    echo "== $name (mode=$mode flow=${flow:-none})"
    start_emu "$mode" "$flow"
    wait_mark "${flow:-mode=$mode} done" 100 || wait_mark "mode=$mode" 40
    settle
    local wid; wid=$(xdotool search --class koreader 2>/dev/null | head -1)
    [ -n "$wid" ] && xdotool windowmove "$wid" 0 0 2>/dev/null && sleep 1
    timeout 20 import -window root "$OUT/$name.png" 2>/dev/null
    echo "  shot $name: $(stat -c%s "$OUT/$name.png" 2>/dev/null || echo 0) B"
    pkill -9 -f '[k]oreader.sh' 2>/dev/null
    pkill -9 -f '[l]uajit' 2>/dev/null
    pkill -9 -f '[X]vfb' 2>/dev/null
    sleep 2
}

if [ "$#" -eq 0 ]; then set -- home hero shelf settings about more panel stats; fi
for n in "$@"; do run_one "$n"; done
echo "DONE -> $OUT"
