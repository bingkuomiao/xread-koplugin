#!/bin/bash
# xread.koplugin 自动测试公共库（在 WSL Ubuntu 内运行）
# 被 cases/*.sh source，提供模拟器启停、验收标记等待、截图与断言。

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT_DIR="$(dirname "$TESTS_DIR")"
# 默认用仓库内 xread.koplugin（tests/ 与源码同级）；不在仓库布局时回落开发机工作副本。
PLUGIN_SRC="${XREAD_PLUGIN_SRC:-$ROOT_DIR/xread.koplugin}"
[ -d "$PLUGIN_SRC" ] || PLUGIN_SRC="/root/work/xread204r2/xread.koplugin"
# 0.8.52：测试契约基线集中化。版本从 _meta.lua 读取；棘轮阈值统一来自 tests/baseline.json。
# 用例通过 XREAD_VERSION_LINE / XREAD_* 环境变量或 import xread_baseline 取值，不再手写版本号与阈值。
export PYTHONPATH="$TESTS_DIR/lib${PYTHONPATH:+:$PYTHONPATH}"
# 0.8.59：测试契约路径解析。生产路径统一通过 paths.json 的稳定契约 ID 定位；shell 用例用 xread_src。
export XREAD_CONTRACT_MANIFEST="$TESTS_DIR/contracts/paths.json"
xread_src() {
    python3 - "$PLUGIN_SRC" "$@" <<'PY'
import sys
from xread_contract import resolve_path
base = sys.argv[1]
for key in sys.argv[2:]:
    print(resolve_path(key, base))
PY
}
xread_rel() {
    python3 - "$@" <<'PY'
import sys
from xread_contract import resolve_rel
for key in sys.argv[1:]:
    print(resolve_rel(key))
PY
}
if [ -f "$PLUGIN_SRC/_meta.lua" ]; then
    _xread_ver="$(sed -n 's/.*version *= *"\([^"]*\)".*/\1/p' "$PLUGIN_SRC/_meta.lua" | head -1)"
    export XREAD_VERSION="$_xread_ver"
    export XREAD_VERSION_LINE="version = \"$_xread_ver\""
fi
if [ -f "$TESTS_DIR/baseline.json" ]; then
    eval "$(python3 - "$TESTS_DIR/baseline.json" <<'PY'
import json, sys
for k, v in json.load(open(sys.argv[1], encoding="utf-8")).items():
    if isinstance(v, (str, int, float, bool)):
        print("export XREAD_%s=%s" % (k.upper(), v))
PY
)"
fi
# 交付包目录：优先显式覆盖，否则取仓库 release/ 最近一次构建，再回落开发机。
_default_pkg_dir="$(ls -dt "$ROOT_DIR"/release/*/v* 2>/dev/null | head -1)"
[ -n "$_default_pkg_dir" ] || _default_pkg_dir="$(ls -dt /root/work/xread204r2/release/*/v* 2>/dev/null | head -1)"
PKG_DIR="${XREAD_PKG_DIR:-${_default_pkg_dir:-$ROOT_DIR/release/v1}}"
DEPLOY="/opt/koreader/lib/koreader/plugins/xread.koplugin"
KOREADER_DIR="/opt/koreader"
EMU_LOG_DIR="${RUN_DIR:-$TESTS_DIR/reports/manual}"

CASE_ID="${CASE_ID:-case}"
CASE_LOG="$EMU_LOG_DIR/$CASE_ID.case.log"
EMU_LOG="$EMU_LOG_DIR/$CASE_ID.emu.log"
SHOT="$EMU_LOG_DIR/$CASE_ID.png"
STATUS_FILE="$EMU_LOG_DIR/$CASE_ID.status"

FAIL_REASONS=""
EMU_PID=""
XVFB_PID=""
CURRENT_CASE=""

log() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$CASE_LOG"; }

case_begin() {
    CURRENT_CASE="$1"
    mkdir -p "$EMU_LOG_DIR"
    : > "$CASE_LOG"
    : > "$EMU_LOG"
    log "CASE START: $CURRENT_CASE"
}

fail() {
    FAIL_REASONS="$FAIL_REASONS; $1"
    log "  FAIL: $1"
}

# 启动模拟器：emu_start <autotest模式: shelf|open|home> <flow: panel|catalog|shelf|stats|home|cache>
seed_xread_settings() {
    # 0.6.231：settings/xread.lua 会被设置类用例改写并在轮次之间残留
    # （曾出现 cache_depth=none / comic_pages_limit=3 / font_size=26），
    # 会让漫画预取、分页类用例在前置条件上假失败。每条用例启动前统一归位。
    python3 "$TESTS_DIR/lib/seed_settings.py" /root/.config/koreader/settings/xread.lua 2>/dev/null || true
}

emu_start() {
    local mode="$1" flow="${2:-}"
    pkill -9 -f '[X]vfb' 2>/dev/null
    pkill -9 -f '[l]uajit' 2>/dev/null
    # 轮询等旧进程真正退出；pkill 返回不等于进程已消失
    local waited=0
    while [ "$waited" -lt 20 ] && { pgrep -f '[X]vfb' >/dev/null 2>&1 || pgrep -f '[l]uajit' >/dev/null 2>&1; }; do
        sleep 0.1
        waited=$((waited+1))
    done
    rm -f /tmp/.X99-lock 2>/dev/null
    # 0.6.185：除 autotest_once 外还必须清 flow_once —— 插件用 /tmp/xread_flow_once
    # 保证「同一进程内 flow 只跑一次」，残留文件会让下一条用例的 flow 静默不执行。
    rm -f /tmp/xread_autotest_once /tmp/xread_flow_once /root/.config/koreader/history.lua

    # 0.6.195：WSLg 把 /tmp/.X11-unix 挂成只读，Xvfb 建不了 unix socket（X99 创建失败）。
    # 改用 TCP 监听 + DISPLAY=127.0.0.1:99，避免整批用例在 Xvfb 启动阶段就失败。
    export DISPLAY=127.0.0.1:99
    Xvfb :99 -screen 0 1072x1448x24 -nolisten unix -listen tcp >/tmp/xread-xvfb.log 2>&1 &
    XVFB_PID=$!
    # display :99 对应 TCP 6099；探测端口就绪即可，不再固定等 2 秒
    waited=0
    while [ "$waited" -lt 40 ]; do
        (exec 3<>/dev/tcp/127.0.0.1/6099) 2>/dev/null && break
        sleep 0.1
        waited=$((waited+1))
    done
    if ! (exec 3<>/dev/tcp/127.0.0.1/6099) 2>/dev/null; then
        fail "Xvfb :99 未就绪（TCP 6099 无响应）"
        return 1
    fi

    cd "$KOREADER_DIR" || { fail "无法进入 $KOREADER_DIR"; return 1; }
    export EMULATE_READER_W=1072 EMULATE_READER_H=1448 EMULATE_READER_DPI=300
    export LIBGL_ALWAYS_SOFTWARE=1 SDL_VIDEODRIVER=x11
    export XREAD_AUTOTEST="$mode" XREAD_AUTOTEST_ONCE=1
    [ -n "$flow" ] && export XREAD_AUTOTEST_FLOW="$flow" || unset XREAD_AUTOTEST_FLOW
    seed_xread_settings

    timeout ${EMU_TIMEOUT:-240} ./lib/koreader/koreader.sh /root >"$EMU_LOG" 2>&1 &
    EMU_PID=$!
    log "  emulator started: mode=$mode flow=${flow:-none}"
}

# 等待插件输出验收标记。标记只在 XREAD_AUTOTEST* 存在时打印，生产环境无副作用。
emu_wait_mark() {
    local tag="$1" limit="${2:-180}" elapsed=0 start
    start=$(date +%s)
    log "  waiting marker: $tag (limit ${limit}s)"
    while [ "$elapsed" -lt "$limit" ]; do
        if grep -qF "[XREAD_AUTOTEST] $tag" "$EMU_LOG" 2>/dev/null; then
            log "  marker OK: $tag @${elapsed}s"
            return 0
        fi
        if ! kill -0 "$EMU_PID" 2>/dev/null && ! pgrep -f '[l]uajit' >/dev/null 2>&1; then
            fail "模拟器进程已退出但未见标记 $tag"
            return 1
        fi
        sleep 0.5
        elapsed=$(( $(date +%s) - start ))
    done
    fail "超时未见标记: $tag (${limit}s)"
    return 1
}

# 等待画面稳定，避免 Trapper 任务期间截图/点击撞上 Paused 框
emu_settle() {
    # 稳定窗口保持 ≥2s：1s 间隔连续 4 帧相同才提前退出，比原 2s 间隔 3 帧更严格
    local min="${1:-8}" elapsed=0 prev="" same=0 cur tmp="${EMU_LOG_DIR}/.stable.png" start
    start=$(date +%s)
    while [ "$elapsed" -lt "$min" ]; do
        sleep 1
        timeout 15 import -window root "$tmp" 2>/dev/null
        cur=$(md5sum "$tmp" 2>/dev/null | cut -d' ' -f1)
        [ "$cur" = "$prev" ] && same=$((same+1)) || same=0
        prev="$cur"
        elapsed=$(( $(date +%s) - start ))
        [ "$same" -ge 3 ] && break
    done
    log "  settled @${elapsed}s"
}

emu_shot() {
    timeout 20 import -window root "$SHOT" 2>/dev/null
    log "  screenshot: $(stat -c %s "$SHOT" 2>/dev/null || echo 0) bytes"
}

emu_tap() {
    local wid
    wid=$(xdotool search --class koreader 2>/dev/null | head -1)
    [ -z "$wid" ] && wid=$(xdotool search --name KOReader 2>/dev/null | head -1)
    # 0.6.194：先把窗口归位到 (0,0) 再点。Xvfb 没有窗口管理器时 KOReader 窗口
    # 常被摆到 +264+29，`import -window root` 会裁掉右侧，按截图算出来的坐标
    # 点和实际窗口坐标对不上（TC-05 就这样点到了别的图标）。
    if [ -n "$wid" ]; then
        xdotool windowmove "$wid" 0 0
        sleep 1
    fi
    if [ -n "$wid" ]; then
        xdotool mousemove --window "$wid" "$1" "$2"
        xdotool windowactivate --sync "$wid" 2>/dev/null
    else
        xdotool mousemove "$1" "$2"
    fi
    sleep 0.4
    xdotool mousedown 1
    sleep 0.2
    xdotool mouseup 1
    log "  tap: $1,$2"
}

emu_stop() {
    pkill -9 -f '[l]uajit' 2>/dev/null
    [ -n "$XVFB_PID" ] && kill "$XVFB_PID" 2>/dev/null
    pkill -9 -f '[X]vfb' 2>/dev/null
    return 0
}

# 画面上「非背景像素」的占比。只把接近纯白当背景：日间页底色是白，
# 夜间页整屏是深色，会整体算作墨迹（1.0），同样判为「渲染出来了」。
png_ink_ratio() {
    python3 - "$1" <<'PY'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB")
w, h = im.size
px = im.load()
step = max(1, max(w, h) // 400)          # 抽样，1072x1448 约 2px 一取
ink = total = 0
for y in range(0, h, step):
    for x in range(0, w, step):
        r, g, b = px[x, y]
        total += 1
        if not (r > 235 and g > 235 and b > 235):
            ink += 1
print("%.5f" % (ink / total if total else 0.0))
PY
}

# 截图断言：判「画面里有没有东西」，不再按 PNG 字节数卡。
# 旧写法 assert_shot 20000 用文件体积当代理指标，空书架 / 单书卡这种几乎全白的
# 正常页面 PNG 只有 13KB，会被误判成「界面未渲染」（0.7.12 全量回归
# 01_shelf_smoke 就这样假红过一次，同一版本重跑又 PASS）。
# 现在：文件非空且非背景像素占比 ≥ min_ratio 即通过；参数保留为「期望体积」提示，
# 只写日志、不参与成败判定。第二个参数可覆盖墨迹阈值（默认 0.2%）。
assert_shot() {
    local hint="${1:-20000}" size ratio
    local min_ratio="${2:-0.002}"
    size=$(stat -c %s "$SHOT" 2>/dev/null || echo 0)
    if [ "$size" -lt 2000 ]; then
        fail "截图缺失或过小: ${size}B（页面没截出来）"
        return 1
    fi
    ratio=$(png_ink_ratio "$SHOT" 2>/dev/null || echo 0)
    if awk -v r="$ratio" -v m="$min_ratio" 'BEGIN{exit !(r+0 >= m+0)}'; then
        log "  screenshot OK: ${size}B ink=${ratio} (expect>=${min_ratio})"
    else
        fail "截图无内容: ${size}B ink=${ratio} < ${min_ratio}（界面未渲染或卡在启动）"
        return 1
    fi
}

assert_log_contains() {
    local pattern="$1" desc="${2:-$1}"
    if grep -qE "$pattern" "$EMU_LOG" 2>/dev/null; then
        log "  log OK: $desc"
    else
        fail "日志缺少预期内容: $desc ($pattern)"
    fi
}

# 致命错误断言：MuPDF 坏封面警告、后端 500 属环境噪音，不计失败
assert_no_fatal() {
    local fatal
    fatal=$(grep -inE 'UNHANDLED EXCEPTION|attempt to index|attempt to call a nil value|traceback|Lua error|bad argument #' "$EMU_LOG" 2>/dev/null \
        | grep -viE 'failed rendering image' \
        | grep -viE 'traceback 省略' \
        | grep -viE '\[ERR\] [A-Z]{2}[0-9]{4}( stack traceback:|\t)' | head -5)
    if [ -n "$fatal" ]; then
        fail "发现致命错误: $(echo "$fatal" | head -2 | tr '\n' ' ')"
    else
        log "  no fatal errors"
    fi
}

case_finish() {
    local result="PASS"
    [ -n "$FAIL_REASONS" ] && result="FAIL"
    printf '%s\n' "$result" > "$STATUS_FILE"
    printf 'RESULT: %s%s\n' "$result" "$FAIL_REASONS" | tee -a "$CASE_LOG"
    log "CASE END: $CURRENT_CASE"
    return 0
}

# ---------------- 漫画慢速源夹具（TC-38/39/40） ----------------
# 漫画开书的三个放大因素只在「下载窗口 > 8s」时显形，需要一个可控慢图源。
# 夹具不校验 token，所以用例把插件 client 指到它上面就能跑完整个下载链路。
COMIC_SRC_PORT=""
COMIC_SRC_PID=""
COMIC_SRC_LOG=""

comic_src_start() {
    local port="${1:-7790}"
    COMIC_SRC_PORT="$port"
    COMIC_SRC_LOG="$EMU_LOG_DIR/comic_src_${port}.log"
    pkill -f "comic_slow_src.py --port $port" 2>/dev/null
    python3 "$TESTS_DIR/lib/comic_slow_src.py" --port "$port" >"$COMIC_SRC_LOG" 2>&1 &
    COMIC_SRC_PID=$!
    local i=0
    while [ "$i" -lt 30 ]; do
        if curl -s -m 2 "http://127.0.0.1:$port/health" 2>/dev/null | grep -q 'comic fixture ok' \
            && curl -s -m 2 "http://127.0.0.1:$port/__stats" 2>/dev/null | grep -q '"pages"'; then
            log "  comic fixture up on 127.0.0.1:$port (pid=$COMIC_SRC_PID)"
            return 0
        fi
        sleep 0.3
        i=$((i+1))
    done
    fail "漫画夹具未能在 ${port} 启动（见 $COMIC_SRC_LOG）"
    return 1
}

comic_src_stop() {
    [ -n "$COMIC_SRC_PID" ] && kill "$COMIC_SRC_PID" 2>/dev/null
    pkill -f "comic_slow_src.py --port" 2>/dev/null
    COMIC_SRC_PID=""
    return 0
}

# 取夹具请求计数（images=真实下过几张图 → 能直接证明「有没有下两遍」）
comic_src_stat() {
    curl -s -m 3 "http://127.0.0.1:${COMIC_SRC_PORT}/__stats" 2>/dev/null
}

# 从 __stats JSON 里取一个字段
comic_src_field() {
    comic_src_stat | sed -n "s/.*\"$1\": *\([0-9]*\).*/\1/p"
}

# 截图几何用例先切回日间模式：夜间反色会让「白面板/黑面板」像素扫描失真。
force_day_mode() {
    python3 - <<'PY'
import re
p = "/root/.config/koreader/settings.reader.lua"
try:
    s = open(p, encoding="utf-8").read()
except FileNotFoundError:
    raise SystemExit(0)
s2 = re.sub(r'\["night_mode"\]\s*=\s*true', '["night_mode"] = false', s)
if s2 != s:
    open(p, "w", encoding="utf-8").write(s2)
PY
}

# ---- 本地小说夹具（0.6.260：让长稳/开书用例彻底脱网，不再依赖 NAS）----
novel_src_start() {
    local port="${1:-7791}"
    NOVEL_SRC_PORT="$port"
    NOVEL_SRC_LOG="$EMU_LOG_DIR/novel_src_${port}.log"
    pkill -f "novel_fixture_src.py --port $port" 2>/dev/null
    python3 "$TESTS_DIR/lib/novel_fixture_src.py" --port "$port" >"$NOVEL_SRC_LOG" 2>&1 &
    NOVEL_SRC_PID=$!
    local i=0
    while [ "$i" -lt 30 ]; do
        if curl -s -m 2 "http://127.0.0.1:$port/health" >/dev/null 2>&1; then
            log "  novel fixture up on 127.0.0.1:$port (pid=$NOVEL_SRC_PID)"
            return 0
        fi
        sleep 0.3
        i=$((i+1))
    done
    fail "小说夹具未能在 ${port} 启动（见 $NOVEL_SRC_LOG）"
    return 1
}

novel_src_stop() {
    [ -n "$NOVEL_SRC_PID" ] && kill "$NOVEL_SRC_PID" 2>/dev/null
    pkill -f "novel_fixture_src.py --port" 2>/dev/null
    NOVEL_SRC_PID=""
    return 0
}

# 把插件设置里的服务端地址/账号指到本地夹具；同时备份原设置，用例结束必须还原。
SETTINGS_FILE="/root/.config/koreader/settings/xread.lua"
seed_address() {
    local url="$1" user="${2:-fixture}" pass="${3:-fixture}"
    [ -f "$SETTINGS_FILE.bak_fixture" ] || cp -a "$SETTINGS_FILE" "$SETTINGS_FILE.bak_fixture" 2>/dev/null
    python3 - "$SETTINGS_FILE" "$url" "$user" "$pass" <<'PY'
import re, sys
path, url, user, pwd = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
txt = open(path, encoding="utf-8").read()
kv = {"address": url, "username": user, "password": pwd,
      "account_name": user, "last_book_url": ""}
for k, v in kv.items():
    pat = re.compile(r'^(\s*)\["' + re.escape(k) + r'"\]\s*=\s*.*?,?\s*$', re.M)
    line = '%s["%s"] = %s,' % (r'\1', k, '"' + v.replace('"', '') + '"')
    if pat.search(txt):
        txt = pat.sub(lambda m, l=line: l.replace(r'\1', m.group(1)), txt, count=1)
    else:
        idx = txt.rstrip().rfind("}")
        if idx > 0:
            txt = txt[:idx].rstrip() + '\n    ["%s"] = "%s",\n}\n' % (k, v.replace('"', ''))
open(path, "w", encoding="utf-8").write(txt)
PY
}

# 0.7.19：默认后端 http://127.0.0.1:7777 是可达的，离线用例必须自己把地址钉到
# 无人监听的 127.0.0.1:9，否则「无网」前提不成立（会走在线分支或上传成功）。
# 用例结束照常 settings_restore 还原；账号沿用当前凭据，避免影响地址回显类断言。
seed_offline_address() {
    seed_address "http://127.0.0.1:9" "bingkuomiao" "12345678"
}

settings_restore() {
    if [ -f "$SETTINGS_FILE.bak_fixture" ]; then
        mv -f "$SETTINGS_FILE.bak_fixture" "$SETTINGS_FILE"
        log "  settings restored"
        return 0
    fi
    # 0.6.260：没有备份说明上一次进程被强杀/手工脚本改过设置，地址可能还被钉在
    # 夹具端口上（后续用例会集体打不开书）。这里无条件把地址与令牌拉回当前后端默认。
    # 0.7.19：后续后端统一为 http://127.0.0.1:7777（本机 xread 服务，WSL1 与 Windows
    # 共享 localhost 可直接连）；无备份时把夹具地址拉回这个默认，而不是旧的 NAS IP。
    if [ -f "$SETTINGS_FILE" ] && grep -q '127\.0\.0\.1:7791\|"fixture-token"' "$SETTINGS_FILE"; then
        python3 - "$SETTINGS_FILE" <<'PY'
import re, sys
path = sys.argv[1]
txt = open(path, encoding="utf-8").read()
txt = txt.replace("http://127.0.0.1:7791", "http://127.0.0.1:7777")
txt = txt.replace('["token"] = "fixture-token"', '["token"] = ""')
open(path, "w", encoding="utf-8").write(txt)
PY
        log "  settings reset to NAS (no backup)"
    fi
}
