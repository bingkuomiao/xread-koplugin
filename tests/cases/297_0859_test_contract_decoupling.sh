#!/bin/bash
# TC-297 0.8.59 测试契约解耦：
# ① 版本唯一来源仍为 _meta.lua，用例零硬编码当前版本断言/过期版本消息；
# ② 生产路径统一经 tests/contracts/paths.json + tests/lib/xread_contract.py 解析；
# ③ 新增路径字面量与未迁移 read 辅助函数受基线棘轮约束。
CASE_ID="297_0859_test_contract_decoupling"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-297 0.8.59 测试契约解耦"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, re
from pathlib import Path
from xread_baseline import BASELINE, VERSION, VERSION_LINE
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
root = plugin.parent
cases = root / "tests/cases"
def read(rel): return C.read_text(rel, plugin)

assert VERSION_LINE in read("_meta"), f"版本来源不一致: {VERSION}"
common = (root / "tests/lib/common.sh").read_text(encoding="utf-8")
for token in ("XREAD_CONTRACT_MANIFEST", "xread_contract", "xread_src()"):
    assert token in common, f"common.sh 缺少契约解析入口: {token}"

# manifest 必须精确覆盖当前生产 Lua，无缺失/重复
actual = {p.relative_to(plugin).as_posix() for p in
          list((plugin / "xread").rglob("*.lua")) + [__import__("xread_contract").resolve_path("main", plugin), __import__("xread_contract").resolve_path("_meta", plugin)]}
mapped = set(C.MODULES.values())
assert len(actual) == BASELINE["prod_files"], f"生产文件数异常: {len(actual)}"
assert actual == mapped, f"路径契约清单与生产文件不一致: missing={sorted(actual - mapped)[:3]} extra={sorted(mapped - actual)[:3]}"
assert len(C.MODULES) == len(mapped), "路径契约清单存在重复物理路径"

# 模拟搬迁：稳定契约 ID 仍按旧路径调用，应解析到新路径
sim = {"core/lifecycle": "xread/feature/moved_lifecycle.lua"}
assert C.resolve_rel("xread/core/lifecycle.lua", sim) == "xread/feature/moved_lifecycle.lua"
assert C.resolve_rel("core/lifecycle", sim) == "xread/feature/moved_lifecycle.lua"
assert C.resolve_rel("xread/brand_new.lua", sim) == "xread/brand_new.lua"
assert C.resolve_path("core/lifecycle", plugin) == __import__("xread_contract").resolve_path("core/lifecycle", plugin)
assert C.resolve_path("core/lifecycle", root) == __import__("xread_contract").resolve_path("core/lifecycle", plugin)
assert C.resolve_path("tests/baseline.json", root) == root / "tests/baseline.json"

# 历史 read(rel) 辅助函数迁移覆盖（剩余自定义分支受棘轮约束）
raw_reads = []
for p in sorted(cases.glob("*.sh")):
    lines = p.read_text(encoding="utf-8").splitlines()
    for i, line in enumerate(lines):
        if "def read(rel)" in line:
            block = "\n".join(lines[i:i + 12])
            if "xread_contract" not in block and "C.read_text" not in block:
                raw_reads.append(p.name)
assert len(raw_reads) <= BASELINE["legacy_test_read_defs_max"], \
    f"未走契约解析的 read 辅助函数上涨: {len(raw_reads)} {sorted(set(raw_reads))}"

# 历史路径字面量棘轮：新增用例不得再扩大硬编码路径面
path_re = re.compile(r'(?:xread/[\w/]+\.lua|main\.lua|_meta\.lua)')
literal_refs = sum(len(path_re.findall(line))
                   for p in cases.glob("*.sh")
                   for line in p.read_text(encoding="utf-8").splitlines()
                   if not line.strip().startswith("#"))
assert literal_refs <= BASELINE["test_path_literals_max"], \
    f"测试路径字面量上涨: {literal_refs} > {BASELINE['test_path_literals_max']}"

# 版本硬编码扫描：禁止当前版本精确断言、过期「版本号未推进到」消息与基线数值双重硬编码
cmp_re = re.compile(r'(?:VERSION|XREAD_VERSION|version|ver)\s*(?:==|!=)\s*["\']\d+\.\d+\.\d+["\']')
stale_re = re.compile(r'版本号未推进到\s*0\.\d+\.\d+')
base_re = re.compile(r'BASELINE\[[^\]]+\]\s*==\s*\d+')
bad = []
for p in sorted(cases.glob("*.sh")):
    for i, line in enumerate(p.read_text(encoding="utf-8").splitlines(), 1):
        if line.strip().startswith("#"):
            continue
        if cmp_re.search(line) or stale_re.search(line) or base_re.search(line):
            bad.append(f"{p.name}:{i}")
assert not bad, "仍存在硬编码版本/基线契约: " + ", ".join(bad[:5])

t290 = (cases / "290_0852_arch_batch37.sh").read_text(encoding="utf-8")
for token in ("cmp_re", "stale_re", "版本号未推进到"):
    assert token in t290, f"TC-290 版本守护缺少: {token}"
print(f"contract_decoupling=1 modules={len(C.MODULES)} raw_reads={len(raw_reads)} literals={literal_refs}")
PY
[ "$?" -eq 0 ] || fail "0.8.59 测试契约解耦检查未通过"

src="$(xread_src xread/core/lifecycle.lua)"
[ -f "$src" ] || fail "shell xread_src 未解析到契约文件: $src"
case "$src" in
    */xread/core/lifecycle.lua) ;;
    *) fail "shell xread_src 返回路径异常: $src" ;;
esac

case_finish