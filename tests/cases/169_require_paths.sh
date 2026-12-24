#!/bin/bash
# TC-169 动态 require 路径有效性 + 简繁转换链路（0.7.1）
# 背景：0.7.0 把模块按层搬进 xread/<层>/ 时，core/local_util.lua 里懒加载的
#       require("xread/zh_convert") 没跟着改，文件已搬到 xread/core/。这行被
#       Err.safe 包着，require 失败**静默返回原字符串**——简繁转换整条链路失效，
#       而全量回归、lint（require 是当参数传的，slash_require 规则不认）、十条
#       相关用例都没发现。本用例把这类「字符串写路径」的 require 全部翻出来验一遍。
# 步骤（不依赖模拟器）：
#   1) 扫源码里所有 require/loadfile 的字符串参数，凡是 xread.* 的，映射成文件路径查存在
#   2) 用 KOREADER 自带 luajit 真加载 zh_convert，转换「汉字」应出繁体「漢字」
# 断言：无悬空路径、zh_convert 可加载且导出 convert、转换结果与原文不同
CASE_ID="169_require_paths"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-169 动态 require 路径有效性"

[ -d "$DEPLOY/xread" ] || { fail "部署目录不存在: $DEPLOY"; case_finish; exit 0; }

LUAJIT="$KOREADER_DIR/lib/koreader/luajit"
[ -x "$LUAJIT" ] || { fail "找不到 luajit: $LUAJIT"; case_finish; exit 0; }

# 1) 静态扫描：require 后面跟的字符串参数（含 Err.safe(..., require, "xread.x") 这种传参）
#    只认以 xread 开头的模块名，KOReader 自带模块（ui/uimanager、ffi/util 等）不在包内，跳过。
bad=0
checked=0
while IFS= read -r line; do
    file="${line%%:*}"
    mod=$(printf '%s' "$line" | grep -oP 'require\s*[,((]\s*"\K[^"]+' | tail -1)
    [ -n "$mod" ] || continue
    case "$mod" in
        xread*) ;;
        *) continue ;;
    esac
    rel=$(printf '%s' "$mod" | tr '.' '/')
    checked=$((checked+1))
    if [ ! -f "$DEPLOY/$rel.lua" ]; then
        fail "悬空 require: ${file#$DEPLOY/} → \"$mod\"（$rel.lua 不存在）"
        bad=$((bad+1))
    fi
done < <(grep -rn 'require[[:space:]]*[,((][[:space:]]*"xread' "$DEPLOY/xread" 2>/dev/null)

log "  静态扫描 xread.* require $checked 处，悬空 $bad 处"

# 2) 真加载验证：把 local_util 里那行懒加载的模块名取出来，按同一个名字 require
ZH_MOD=$(grep -oP 'Err\.safe\("misc", "main\.zh\.load", nil, require, "\K[^"]+' "$DEPLOY/$(xread_rel core/local_util)" | head -1)
if [ -z "$ZH_MOD" ]; then
    fail "local_util.lua 里找不到简繁模块的懒加载语句"
else
    log "  简繁模块懒加载名: $ZH_MOD"
    out=$("$LUAJIT" -e "
        package.path = [[$DEPLOY/?.lua;]] .. package.path
        local ok, mod = pcall(require, [[$ZH_MOD]])
        if not ok then print('LOAD_FAIL ' .. tostring(mod)); os.exit(0) end
        if type(mod) ~= 'table' or type(mod.convert) ~= 'function' then
            print('NO_CONVERT'); os.exit(0)
        end
        local t = mod.convert('汉字', 't')
        local s = mod.convert('漢字', 's')
        print('T=' .. tostring(t) .. ' S=' .. tostring(s))
    " 2>&1)
    log "  $out"
    printf '%s' "$out" | grep -q 'LOAD_FAIL' && fail "按源码里的模块名加载失败：$out"
    printf '%s' "$out" | grep -q 'NO_CONVERT' && fail "模块没导出 convert"
    printf '%s' "$out" | grep -q 'T=漢字' || fail "转繁体不对：$out"
    printf '%s' "$out" | grep -q 'S=汉字' || fail "转简体不对：$out"
fi

case_finish
