#!/bin/bash
# xread.koplugin 自动测试统一入口（在 WSL Ubuntu 内运行）
# 用法：
#   bash tests/run_all.sh              # 功能全套（82 条；性能 82/85 走 --perf）
#   bash tests/run_all.sh --quick      # 快速（仅语法+交付包一致性，秒级）
#   bash tests/run_all.sh --perf       # 独立性能批（82 首页构建 + 85 书架构建，先等机器空闲）
#   bash tests/run_all.sh --only 03_toolbar 04_catalog
#   bash tests/run_all.sh --resume    # 可续跑：结果落盘 .resume/<MODE>.tsv，重跑跳过已 PASS 的用例
# 每次运行独立归档到 tests/reports/<时间戳>/，含逐用例日志、截图与 SUMMARY.md。

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$TESTS_DIR")"
RUN_DIR="$TESTS_DIR/reports/$(date +%Y%m%d-%H%M%S)"
export RUN_DIR
mkdir -p "$RUN_DIR"

# --resume：可续跑模式。切执行环境会把 WSL 里的进程带走，整跑 60+ 分钟必然被打断，
# 所以把逐用例结果落到 tests/.resume/<MODE>.tsv，重跑时自动跳过已 PASS 的用例。
RESUME=0
_args=()
for _a in "$@"; do
    if [ "$_a" = "--resume" ]; then RESUME=1; else _args+=("$_a"); fi
done
set -- "${_args[@]}"

MODE="${1:---full}"
PERF_MODE=0
if [ "$MODE" = "--quick" ]; then
    scripts=("$TESTS_DIR/cases/09_syntax.sh" "$TESTS_DIR/cases/10_package_consistency.sh")
elif [ "$MODE" = "--perf" ]; then
    PERF_MODE=1
    scripts=("$TESTS_DIR/cases/82_home_build_perf.sh" "$TESTS_DIR/cases/85_shelf_build_perf.sh")
elif [ "$MODE" = "--only" ]; then
    shift
    scripts=()
    for id in "$@"; do
        [ -f "$TESTS_DIR/cases/$id.sh" ] && scripts+=("$TESTS_DIR/cases/$id.sh") || echo "未知用例: $id"
    done
else
    scripts=()
    for f in "$TESTS_DIR"/cases/*.sh; do
        case "$(basename "$f")" in
            82_home_build_perf.sh|85_shelf_build_perf.sh) continue ;;
        esac
        scripts+=("$f")
    done
fi

STATE_DIR="$TESTS_DIR/.resume"
case "$MODE" in
    --only)
        # 不同 --only 子集各用各的状态文件，避免互相跳过
        _h=$(printf '%s\n' "${scripts[@]}" | md5sum | cut -c1-8)
        STATE_FILE="$STATE_DIR/only-$_h.tsv" ;;
    --perf) STATE_FILE="$STATE_DIR/perf.tsv" ;;
    *)      STATE_FILE="$STATE_DIR/full.tsv" ;;
esac
mkdir -p "$STATE_DIR"
[ "$RESUME" -eq 1 ] && touch "$STATE_FILE"

PASS=0
FAIL=0
printf '# xread.koplugin 自动测试报告\n\n' > "$RUN_DIR/SUMMARY.md"
printf -- '- 时间：%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" >> "$RUN_DIR/SUMMARY.md"
printf -- '- 模式：%s\n' "$MODE" >> "$RUN_DIR/SUMMARY.md"
printf -- '- 环境：WSL1 Ubuntu + KOReader 模拟器 1072x1448 dpi300\n\n' >> "$RUN_DIR/SUMMARY.md"
printf '| 用例 | 结果 | 说明 | 截图 |\n|---|---|---|---|\n' >> "$RUN_DIR/SUMMARY.md"

echo "Reports: $RUN_DIR"
echo "Cases: ${#scripts[@]}"

if [ "$PERF_MODE" -eq 1 ]; then
    waited=0
    load=""
    while [ "$waited" -lt 300 ]; do
        load=$(awk '{print $1}' /proc/loadavg)
        if awk -v l="$load" 'BEGIN { exit (l <= 1.0) ? 0 : 1 }' && ! pgrep -f '[l]uajit' >/dev/null; then
            echo "perf idle gate: load=$load waited=${waited}s"
            printf -- '- 性能门禁：load=%s，等待 %ss 后采样\n' "$load" "$waited" >> "$RUN_DIR/SUMMARY.md"
            break
        fi
        sleep 15
        waited=$((waited + 15))
    done
    if [ "$waited" -ge 300 ]; then
        echo "perf idle gate timeout: load=$load"
        printf -- '- 性能门禁：超时，load=%s\n' "$load" >> "$RUN_DIR/SUMMARY.md"
        exit 2
    fi
    sync
    sleep 5
fi

for script in "${scripts[@]}"; do
    id="$(basename "$script" .sh)"
    if [ "$RESUME" -eq 1 ] && grep -q "^$id	PASS$" "$STATE_FILE" 2>/dev/null; then
        echo "---- $id ---- (resume: 已 PASS，跳过)"
        # 续跑的 SUMMARY 也保留已跳过用例，保证报告能反映全量 308 条而非只列本次重跑子集。
        printf '| %s | PASS | 续跑跳过（已 PASS） | - |\n' "$id" >> "$RUN_DIR/SUMMARY.md"
        PASS=$((PASS+1))
        continue
    fi
    echo "---- $id ----"
    # 后端偶发挂起/环境抖动会导致单次失败，自动重试一次再判定
    attempt=1
    while [ "$attempt" -le 2 ]; do
        rm -f "$RUN_DIR/$id.status"
        bash "$script" > "$RUN_DIR/$id.runner.log" 2>&1
        rc=$?
        status="$(cat "$RUN_DIR/$id.status" 2>/dev/null || echo ERROR)"
        # 静态护栏用例（91/92/130/152~158 等）不 source common.sh，也没有 case_finish，
        # 只打一行 RESULT: PASS / PASS: ...。以前这里一律读不到 .status 就判 ERROR，
        # 结果这些用例在全量报告里全部记成 FAIL（0.6.288 修）。
        if [ "$status" = "ERROR" ] && [ "$rc" -eq 0 ] \
            && grep -qE '^(RESULT: PASS|PASS: )' "$RUN_DIR/$id.runner.log" 2>/dev/null; then
            status="PASS"
        fi
        if [ "$status" = "PASS" ] && [ "$rc" -eq 0 ]; then break; fi
        if [ "$attempt" -eq 1 ]; then
            cp "$RUN_DIR/$id.runner.log" "$RUN_DIR/$id.attempt1.log" 2>/dev/null
            echo "  retrying $id (attempt 2/2)"
        fi
        attempt=$((attempt+1))
    done
    detail="$(grep '^RESULT:' "$RUN_DIR/$id.runner.log" 2>/dev/null | head -1 | sed 's/^RESULT: PASS$/PASS/')"
    [ -z "$detail" ] && detail="$status"
    [ "$attempt" -gt 1 ] && detail="已重试${attempt}次; $detail"
    shot="-"
    [ -f "$RUN_DIR/$id.png" ] && shot="[$id.png]($id.png)"
    if [ "$RESUME" -eq 1 ]; then
        # 同用例只保留最新结果：失败用例续跑通过后必须替换旧 FAIL 行，
        # 否则 full.tsv 同时留 FAIL/PASS，续跑状态计数与“未过”列表都会失真。
        _tmp_state="${STATE_FILE}.tmp.$$"
        awk -F '\t' -v id="$id" '$1 != id' "$STATE_FILE" > "$_tmp_state" 2>/dev/null || true
        if [ "$status" = "PASS" ] && [ "$rc" -eq 0 ]; then
            printf '%s\tPASS\n' "$id" >> "$_tmp_state"
        else
            printf '%s\tFAIL\t%s\n' "$id" "$detail" >> "$_tmp_state"
        fi
        mv "$_tmp_state" "$STATE_FILE"
    fi
    if [ "$status" = "PASS" ] && [ "$rc" -eq 0 ]; then
        PASS=$((PASS+1))
    else
        FAIL=$((FAIL+1))
        echo "  FAILED: $detail"
    fi
    printf '| %s | %s | %s | %s |\n' "$id" "$status" "$detail" "$shot" >> "$RUN_DIR/SUMMARY.md"
done

printf '\n合计：PASS=%d FAIL=%d\n' "$PASS" "$FAIL" | tee -a "$RUN_DIR/SUMMARY.md"
if [ "$RESUME" -eq 1 ]; then
    _p=$(grep -c "	PASS$" "$STATE_FILE" 2>/dev/null || true); _p=${_p:-0}
    _f=$(grep -c "	FAIL	" "$STATE_FILE" 2>/dev/null || true); _f=${_f:-0}
    printf '续跑状态：%s 里已 PASS %s 条、未过 %s 条（重跑本命令会自动跳过已 PASS）\n' \
        "$STATE_FILE" "$_p" "$_f" | tee -a "$RUN_DIR/SUMMARY.md"
fi
echo "Summary: $RUN_DIR/SUMMARY.md"
[ "$FAIL" -eq 0 ]
