#!/bin/bash
# TC-310 生命周期显式 scope 与视图级 closed guard 白名单契约：
# ① 禁止隐式 pick_scope/current_scope，Timer/Poll/Subproc/AsyncHttp/next_tick 必须显式传 scope；
# ② 生产代码 _miu_closed/_closed 只允许窗口身份判断或关闭幂等，数量按白名单精确锁定（棘轮只降不升）；
# ③ 异步迟到回调必须由 Lifecycle.bind/add_cleanup/显式 scope 拦截，禁止新增字符串拼接绕过扫描。
CASE_ID="310_0873_lifecycle_explicit_scope_contract"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-310 生命周期显式 scope 与视图 closed guard 白名单契约"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import json, os, re
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
contract = plugin.parent / "tests" / "contracts" / "view_lifecycle_whitelist.json"

def strip_comments_strings(s):
    out = []
    i, n = 0, len(s)
    while i < n:
        if s.startswith("--[[", i):
            j = s.find("]]", i + 4)
            j = n if j < 0 else j + 2
            out.append("".join("\n" if c == "\n" else " " for c in s[i:j]))
            i = j
        elif s.startswith("--", i):
            j = s.find("\n", i)
            j = n if j < 0 else j
            out.append(" " * (j - i))
            i = j
        elif s[i] in "\"'":
            q = s[i]
            j = i + 1
            while j < n:
                if s[j] == "\\":
                    j += 2
                    continue
                if s[j] == q:
                    j += 1
                    break
                j += 1
            out.append(" " * (j - i))
            i = j
        else:
            out.append(s[i])
            i += 1
    return "".join(out)

word_re = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")

def split_args(src, start):
    depth, block, i, n, last, args = 0, 0, start, len(src), start, []
    while i < n:
        c = src[i]
        if c.isascii() and (c.isalpha() or c == "_"):
            w = word_re.match(src, i).group(0)
            if w in ("function", "if", "do", "repeat"):
                block += 1
            elif w in ("end", "until") and block > 0:
                block -= 1
            i += len(w)
            continue
        if c in "({[":
            depth += 1
        elif c in ")}]":
            if depth == 0 and c == ")":
                args.append(src[last:i].strip())
                return args, i
            depth -= 1
        elif c == "," and depth == 0 and block == 0:
            args.append(src[last:i].strip())
            last = i + 1
        i += 1
    return args, n

life = C.read_text("core/lifecycle", plugin)
for bad in ("pick_scope", "current_scope"):
    assert bad not in life, f"core/lifecycle 仍存在隐式 scope 入口: {bad}"
for api in ("function M.require", "function M.app", "function M.task", "missing_scope", "last_missing"):
    assert api in life, f"core/lifecycle 缺少显式 scope 协议标记: {api}"
for rel, token in (("core/timer", "LC.require(scope"), ("core/poll", "LC.require(scope"),
                   ("core/subproc", "LC.require(scope"), ("net/async_http", 'LC.require(opts.scope')):
    assert token in C.read_text(rel, plugin), f"{rel} 未接入显式 scope require"

files = [p for p in (plugin / "xread").rglob("*.lua")] + [C.resolve_path("main", plugin)]
patterns = [
    (re.compile(r"(?<![\w.])(?:D\.)?Timer\.after\s*\("), 4, "Timer.after"),
    (re.compile(r"(?<![\w.])(?:D\.)?Timer\.fire\s*\("), 4, "Timer.fire"),
    (re.compile(r"(?<![\w.])(?:D\.)?Timer\.next_tick\s*\("), 2, "Timer.next_tick"),
    (re.compile(r"(?<![\w.])(?:D\.)?Poll\.every\s*\("), 4, "Poll.every"),
    (re.compile(r"(?<![\w.])LC\.next_tick\s*\("), 2, "LC.next_tick"),
    (re.compile(r"(?<![\w.])(?:Safe|Err|U)\.next_tick\s*\("), 2, "next_tick"),
    (re.compile(r"(?:services)\.lifecycle\.next_tick\s*\("), 2, "lifecycle.next_tick"),
    (re.compile(r"(?<![\w.])(?:L|LC|self\.lifecycle)\.add_cleanup\s*\("), 2, "add_cleanup"),
    (re.compile(r"(?<![\w.])(?:L|LC|self\.lifecycle)\.bind\s*\("), 2, "bind"),
]
sub_re = re.compile(r"(?<![\w.])(?:(?:SHARED|Shared)\.services\.|[Dd]\.)?[Ss]ubproc\.(track|watch|watchPid)\s*\(")
http_re = re.compile(r"(?<![\w.])(?:(?:SHARED|Shared)\.services\.|D\.)?AsyncHttp\.get\s*\(")
missing, total = [], 0
for p in files:
    s = p.read_text(encoding="utf-8")
    masked = strip_comments_strings(s)
    for pat, need, name in patterns:
        for m in pat.finditer(masked):
            args, _ = split_args(masked, m.end())
            total += 1
            if len(args) < need or args[need - 1].strip() in ("", "nil"):
                missing.append(f"{p.relative_to(plugin)}:{s.count(chr(10), 0, m.start()) + 1}: {name} 缺少显式 scope")
    for m in sub_re.finditer(masked):
        args, _ = split_args(masked, m.end())
        total += 1
        kind = m.group(1)
        if kind == "track":
            ok = len(args) >= 3 and args[2].strip() not in ("", "nil")
        else:
            ok = len(args) >= 2 and re.search(r"(?:^|[,{\s])scope\s*=", args[1]) is not None
        if not ok:
            missing.append(f"{p.relative_to(plugin)}:{s.count(chr(10), 0, m.start()) + 1}: Subproc.{kind} 缺少显式 scope")
    for m in http_re.finditer(masked):
        args, _ = split_args(masked, m.end())
        total += 1
        ok = len(args) >= 2 and re.search(r"(?:^|[,{\s])scope\s*=", args[1]) is not None
        if not ok:
            missing.append(f"{p.relative_to(plugin)}:{s.count(chr(10), 0, m.start()) + 1}: AsyncHttp.get 缺少显式 scope")
assert not missing, "异步调用缺少显式 scope:\n" + "\n".join(missing[:40])

wl = json.loads(contract.read_text(encoding="utf-8"))
allowed = set(wl["policy"]["allowed_reasons"])
assert allowed == {"window_identity", "close_idempotency"}, "白名单理由集合被放宽"
pat = re.compile(r"\b(?:_miu_closed|_closed)\b")
actual = {}
for p in files:
    n = sum(len(pat.findall(l.split("--", 1)[0])) for l in p.read_text(encoding="utf-8").splitlines())
    if n:
        actual[str(p.relative_to(plugin))] = n
expected = {k: v["count"] for k, v in wl["files"].items()}
for rel, info in wl["files"].items():
    assert info["reason"] in allowed, f"{rel} 局部 closed guard 未归入合法白名单理由"
    assert info["reason"] != "async_cancellation"
extra = {k: actual[k] for k in set(actual) - set(expected)}
growth = {k: (v, expected[k]) for k, v in actual.items() if k in expected and v > expected[k]}
shrink = {k: (v, expected[k]) for k, v in actual.items() if k in expected and v < expected[k]}
missing_files = sorted(set(expected) - set(actual))
assert not extra, f"新增未登记局部 closed guard: {extra}"
assert not growth, f"局部 closed guard 超出白名单基线: {growth}"
assert not shrink and not missing_files, f"局部 closed guard 已减少，请同步收紧白名单: {shrink or missing_files}"
assert sum(actual.values()) == wl["total"], "局部 closed guard 总数与白名单总基线不一致"
print(f"explicit_scope_calls={total} local_closed_guards={sum(actual.values())} files={len(actual)}")
PY
[ "$?" -eq 0 ] || fail "生命周期显式 scope/closed guard 白名单契约未通过"

case_finish