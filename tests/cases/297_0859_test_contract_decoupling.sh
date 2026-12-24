#!/bin/bash
# TC-297 0.8.59 测试契约解耦：
# ① 版本唯一来源仍为 _meta.lua，用例零硬编码当前版本断言/过期版本消息；
# ② 生产路径统一经 tests/contracts/paths.json + tests/lib/xread_contract.py 解析；
# ③ 新增路径字面量与未迁移 read 辅助函数受基线棘轮约束。
CASE_ID="297_0859_test_contract_decoupling"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-297 0.8.59 测试契约解耦"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import ast, os, re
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
          list((plugin / "xread").rglob("*.lua")) + [C.resolve_path("main", plugin), C.resolve_path("_meta", plugin)]}
mapped = set(C.MODULES.values())
assert len(actual) == BASELINE["prod_files"], f"生产文件数异常: {len(actual)}"
assert actual == mapped, f"路径契约清单与生产文件不一致: missing={sorted(actual - mapped)[:3]} extra={sorted(mapped - actual)[:3]}"
assert len(C.MODULES) == len(mapped), "路径契约清单存在重复物理路径"

# 模拟搬迁：稳定契约 ID 仍按旧路径调用，应解析到新路径
moved = C.MODULES["core/lifecycle"].replace("core/lifecycle", "feature/moved_lifecycle")
sim = {"core/lifecycle": moved}
assert C.resolve_rel("core/lifecycle", sim) == moved
assert C.resolve_rel(C.MODULES["core/lifecycle"], sim) == moved
assert C.resolve_rel("brand_new", sim) == "brand_new"
assert C.resolve_path("core/lifecycle", plugin, sim) == plugin / moved
assert C.resolve_path("core/lifecycle", root) == plugin / C.resolve_rel("core/lifecycle")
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

# 历史路径字面量必须清零：后续新增用例不得再出现物理路径字面量
path_re = re.compile(r'(?:xread/[\w/]+\.lua|main\.lua|_meta\.lua)')
literal_refs = sum(len(path_re.findall(line))
                   for p in cases.glob("*.sh")
                   for line in p.read_text(encoding="utf-8").splitlines()
                   if not line.strip().startswith("#"))
assert literal_refs == 0, f"测试路径字面量未清零: {literal_refs}"
assert not BASELINE["test_path_literals_max"], \
    f"test_path_literals_max 未清零: {BASELINE['test_path_literals_max']}"

# 版本硬编码扫描：禁止当前版本精确断言、过期「版本号未推进到」消息与基线数值双重硬编码
cmp_re = re.compile(r'(?:VERSION|XREAD_VERSION|version|ver)\s*(?:==|!=)\s*["\']\d+\.\d+\.\d+["\']')
stale_re = re.compile(r'版本号未推进到\s*0\.\d+\.\d+')
base_re = re.compile(r'BASELINE\[[^\]]+\]\s*==\s*\d+')

def _base_names(tree):
    names = {"BASELINE"}
    changed = True
    while changed:
        changed = False
        for node in ast.walk(tree):
            if isinstance(node, ast.Assign) and isinstance(node.value, ast.Name) and node.value.id in names:
                for tgt in node.targets:
                    if isinstance(tgt, ast.Name) and tgt.id not in names:
                        names.add(tgt.id)
                        changed = True
    return names

def _base_lookup(node, names):
    if isinstance(node, ast.Name) and node.id in names:
        return True
    if isinstance(node, ast.Subscript) and isinstance(node.value, ast.Name) and node.value.id in names:
        return True
    return False

def _const_expr(node, names):
    if isinstance(node, ast.Constant):
        return True
    if isinstance(node, ast.Name):
        return node.id in names
    if isinstance(node, ast.UnaryOp):
        return _const_expr(node.operand, names)
    if isinstance(node, ast.BinOp):
        return _const_expr(node.left, names) and _const_expr(node.right, names)
    if isinstance(node, (ast.Tuple, ast.List, ast.Set)):
        return all(_const_expr(e, names) for e in node.elts)
    if isinstance(node, ast.Dict):
        return all(k is not None and _const_expr(k, names) for k in node.keys) and \
            all(_const_expr(v, names) for v in node.values)
    if isinstance(node, ast.Call) and isinstance(node.func, ast.Name) and node.func.id in ("chr", "int", "str", "ord"):
        return bool(node.args) and all(_const_expr(a, names) for a in node.args)
    return False

def _is_zero(node):
    return isinstance(node, ast.Constant) and node.value == 0

def _const_names(tree):
    stores = {}
    for node in ast.walk(tree):
        if isinstance(node, ast.Name) and isinstance(node.ctx, ast.Store):
            stores[node.id] = stores.get(node.id, 0) + 1
    names = set()
    changed = True
    while changed:
        changed = False
        for node in ast.walk(tree):
            if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
                name = node.targets[0].id
                if stores.get(name) == 1 and name not in names and _const_expr(node.value, names):
                    names.add(name)
                    changed = True
            if isinstance(node, ast.For) and isinstance(node.iter, (ast.Tuple, ast.List)):
                rows = node.iter.elts
                if rows and all(isinstance(r, (ast.Tuple, ast.List)) for r in rows) and isinstance(node.target, (ast.Tuple, ast.List)):
                    for i, tgt in enumerate(node.target.elts):
                        if isinstance(tgt, ast.Name) and stores.get(tgt.id) == 1 and tgt.id not in names and all(len(r.elts) > i and _const_expr(r.elts[i], names) for r in rows):
                            names.add(tgt.id)
                            changed = True
    return names

def _inspect_python(code):
    tree = ast.parse(code)
    consts = _const_names(tree)
    bases = _base_names(tree)
    issues = []
    for node in ast.walk(tree):
        if isinstance(node, ast.Subscript) and isinstance(node.value, ast.Name) and node.value.id in bases:
            sl = node.slice
            if not ((isinstance(sl, ast.Constant) and isinstance(sl.value, str)) or isinstance(sl, ast.Name)):
                issues.append(f"L{node.lineno}: BASELINE 键必须是静态字符串或变量，禁止动态拼接")
        if isinstance(node, ast.Attribute) and isinstance(node.value, ast.Name) and node.value.id in bases:
            issues.append(f"L{node.lineno}: 禁止通过 BASELINE 属性/方法间接读取: {node.attr}")
        if isinstance(node, ast.Call) and any(isinstance(a, ast.Name) and a.id in bases for a in node.args):
            issues.append(f"L{node.lineno}: 禁止把 BASELINE 传给其他调用间接读取")
        if isinstance(node, ast.Compare):
            left = node.left
            for op, right in zip(node.ops, node.comparators):
                pairs = ((left, right), (right, left))
                for base_side, const_side in pairs:
                    if not _base_lookup(base_side, bases) or not _const_expr(const_side, consts):
                        continue
                    if isinstance(op, (ast.Eq, ast.NotEq)) or not _is_zero(const_side):
                        issues.append(f"L{node.lineno}: BASELINE 与常量双重硬编码")
                left = right
    return issues

def _py_blocks(text):
    lines = text.splitlines()
    i = 0
    while i < len(lines):
        m = re.search(r"<<-?\s*['\"]?([A-Za-z_][A-Za-z0-9_]*)['\"]?", lines[i])
        if not m:
            i += 1
            continue
        delim = m.group(1)
        j = i + 1
        while j < len(lines) and lines[j].strip() != delim:
            j += 1
        if "python" in lines[i] or delim.upper().startswith("PY"):
            yield i + 2, "\n".join(lines[i + 1:j])
        i = j + 1

bad = []
for p in sorted(cases.glob("*.sh")):
    text = p.read_text(encoding="utf-8")
    for i, line in enumerate(text.splitlines(), 1):
        if line.strip().startswith("#"):
            continue
        if cmp_re.search(line) or stale_re.search(line) or base_re.search(line):
            bad.append(f"{p.name}:{i}")
    for start_line, code in _py_blocks(text):
        try:
            issues = _inspect_python(code)
        except SyntaxError as e:
            bad.append(f"{p.name}:{start_line}: Python 解析失败 {e}")
            continue
        for issue in issues:
            bad.append(f"{p.name}:{start_line}: {issue}")
assert not bad, "仍存在硬编码版本/基线契约: " + ", ".join(bad[:5])

# 守护规则自检：字符串拼接 / chr / 局部常量 / 反向比较 / .get / 别名 / 链式上界均必须被拦截
bad_samples = (
    'BASELINE' + '["dep" + "_edges_max"] == 666',
    'DEP_EDGES_CAP = 666\nassert BASELINE["dep_edges_max"] == DEP_EDGES_CAP',
    'CAP = 600 + 66\nassert BASELINE["dep_edges_max"] == CAP',
    'CAP = 666\nassert BASELINE[chr(100) + "ep_edges_max"] == CAP',
    'for _k, cap in (("dep_edges_max", 666),):\n    assert BASELINE[_k] == cap',
    'assert 666 == BASELINE["dep_edges_max"]',
    'assert BASELINE.get("dep_edges_max") == 666',
    'B = BASELINE\nassert B.get("dep_edges_max") == 666',
    'assert len(edges) <= BASELINE["dep_edges_max"] <= 671',
    'assert dict(BASELINE)["dep_edges_max"] == 666',
)
for sample in bad_samples:
    assert _inspect_python(sample), f"基线守护自检未拦截绕过写法: {sample!r}"
assert not _inspect_python('assert 0 < BASELINE["dep_edges_max"]'), "基线正数健康检查不应误报"
assert not _inspect_python('cap = BASELINE[cap_key]\nassert n <= cap'), "基线变量键读取不应误报"

t290 = (cases / "290_0852_arch_batch37.sh").read_text(encoding="utf-8")
for token in ("cmp_re", "stale_re", "版本号未推进到"):
    assert token in t290, f"TC-290 版本守护缺少: {token}"
print(f"contract_decoupling=1 modules={len(C.MODULES)} raw_reads={len(raw_reads)} literals={literal_refs}")
PY
[ "$?" -eq 0 ] || fail "0.8.59 测试契约解耦检查未通过"

src="$(xread_src core/lifecycle)"
[ -f "$src" ] || fail "shell xread_src 未解析到契约文件: $src"
rel="$(xread_rel core/lifecycle)"
[ "$src" = "$PLUGIN_SRC/$rel" ] || fail "shell xread_src 与 xread_rel 不一致: $src / $rel"

case_finish