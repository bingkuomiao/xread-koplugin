#!/usr/bin/env python3
"""xread.koplugin 静态检查（v0.6.261）。

规则采用「基线棘轮」：存量违规记账，只禁止新增。

R1  禁止在 xread/uikit/repaint.lua 之外直接调用 UIManager:setDirty。
    R1a 硬规则：repaint.lua 之外出现 setDirty(..., "full") 一律失败（走 Repaint.setDirty）。
    R1b 硬规则：setDirty(..., Repaint.full_mode()) 也失败（0.6.209 补的盲区）。
R2  禁止 feature 模块之间互相 require（feature/* 只能依赖 ui/data/infra）。
R3  裸 pcall 总数棘轮（0.6.205）：新增异常处理请用 Err.safe。
R4  错误号不得当用户消息（0.6.260 硬规则）：R4a 源码不许出现 E 号字面量；
    R4b 不许把 err_id / tostring(err) 拼进 text= / InfoMessage 等用户可见文本。
R5  scheduleIn 总量棘轮（0.6.261）：延时任务只能用 core/timer（同 key 会先撤旧拍、
    可按前缀批量撤）或 core/poll；不许再新增裸 scheduleIn。0.6.260 的封面补救循环
    就是自调度只作废 generation、没撤已排队那一拍，闭包把整棵首页 widget 树拖住。
R6  裸全局赋值（0.6.261 硬规则）：文件顶层 `name = ...` 必须是本文件已 local 过的
    名字；否则会往 _G 里塞状态，多实例/热重载后互相踩。
R7  单函数长度棘轮（0.6.261）：>= r7_cap 行的巨型函数只许减少，已有巨型函数再长
    r7_slack 行以上即失败。
R9  内部模块必须用点号 require（0.6.277 硬规则）：require("xread/a/b") 与
    require("xread.a.b") 在 package.loaded 里是两条键，会各自执行一遍模块体——
    模块级 local 状态被复制成两份（timer 的任务表就是这么裂开的）。dev/ 与 tools/ 不查。
R10 guard 样板（0.7.3 硬规则）：不许再手写 `local function guard(fn, ...) return Err.safe(...) end`，
    统一 `local guard = Err.scope(tag, op).safe`（op 保留历史值，日志口径不变）。

用法：
  python3 tools/lint_xread.py            # 检查
  python3 tools/lint_xread.py --update   # 重建基线（评审后手动执行）
"""
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / 'xread'
BASELINE = Path(__file__).resolve().parent / 'lint_baseline.json'

CALL_RE = re.compile(r'UIManager\s*:\s*setDirty\s*\(([^\n]*)\)')
REQUIRE_RE = re.compile(r'require\s*\(\s*"xread\.feature_[\w.]+"\s*\)')
# R4a：错误号字面量（EM0002 / ED0007 / EX0027 …）不许出现在源码字符串里
ERR_ID_LITERAL_RE = re.compile(r'"[A-Z]{1,3}D?\d{3,4}"')
# R4b：把错误号当消息用的痕迹
ERR_ID_VAR_RE = re.compile(r'(\.\.\s*err_id\b)|(tostring\s*\(\s*err\s*\))')
UI_TEXT_HINT_RE = re.compile(r'(text\s*=|InfoMessage|Notification|message\s*=|title\s*=)')
# R5：裸延时调度
SCHEDULE_RE = re.compile(r'UIManager\s*:\s*scheduleIn\s*\(')
# R10：手写 guard 样板（0.7.3）
GUARD_BOILER_RE = re.compile(
    r'local\s+function\s+guard\w*\s*\(\s*fn\s*,\s*\.\.\.\s*\)\s*return\s+Err\s*\.\s*(?:safe|safe_text)\s*\(')
# R6：顶层裸赋值
GLOBAL_ASSIGN_RE = re.compile(r'^([A-Za-z_]\w*)\s*=(?!=)')
LOCAL_DECL_RE = re.compile(r'\blocal[ \t]+(?:function[ \t]+)?([A-Za-z_]\w*(?:[ \t]*,[ \t]*[A-Za-z_]\w*)*)')
# R8：SHARED 顶层只允许显式对象；字段登记在 core/shared.lua 的 FIELDS 中并封口。
# 0.8.70 起识别嵌套字段、顶层泄露和本地别名写入，防止绕过登记表。
SHARED_FIELD_RE = re.compile(r"SHARED\.([A-Za-z_][A-Za-z0-9_]*)")
SHARED_MEMBER_RE = re.compile(r"SHARED\.([A-Za-z_][A-Za-z0-9_]*)\.([A-Za-z_][A-Za-z0-9_]*)")
SHARED_ALIAS_DECL_RE = re.compile(r"\blocal\s+([A-Za-z_]\w*)\s*=\s*(?:env\.)?SHARED(?:\.([A-Za-z_]\w*))?(?![\w.:])")
SHARED_WRITE_RE = re.compile(r"\b([A-Za-z_]\w*)\s*\.\s*([A-Za-z_]\w*)\s*=(?!=)")
SHARED_METHODS = {"clear", "set_ui", "clear_ui", "bind", "clear_context", "clear_session"}


SLASH_REQ_RE = re.compile(r'require\("(xread/[^"]*)"\)')


def guard_boilerplate():
    """R10：手写的 guard 样板行。

    0.7.3 收口前全仓有 20 处 `local function guard(fn, ...) return Err.safe(m, op, nil, fn, ...) end`，
    19 处一字不差。这类「每文件抄一遍」的守卫最怕调用点包了、定义没跟上
    （0.6.230 的 feature_quick_actions 就是这么开书即崩的）。统一改成
    `local guard = Err.scope(tag, op).safe`，由 Err 保证签名与错误号一致。
    """
    out = []
    for f in sorted(SRC.rglob('*.lua')):
        rel = str(f.relative_to(ROOT)).replace('\\', '/')
        text = f.read_text(encoding='utf-8', errors='replace')
        for i, line in enumerate(text.splitlines(), 1):
            if line.lstrip().startswith('--'):
                continue
            if GUARD_BOILER_RE.search(line):
                out.append(f'{rel}:{i}: {line.strip()}')
    return out


def slash_requires():
    """R9：包内（不含 dev/tools）斜杠写法的 require。"""
    out = []
    for f in sorted(ROOT.rglob('*.lua')):
        rel = str(f.relative_to(ROOT)).replace('\\', '/')
        if rel.startswith(('dev/', 'tools/', 'release/')):
            continue
        text = f.read_text(encoding='utf-8', errors='replace')
        for i, line in enumerate(text.splitlines(), 1):
            if line.lstrip().startswith('--'):
                continue
            for m in SLASH_REQ_RE.finditer(line):
                out.append(f'{rel}:{i}: require("{m.group(1)}")')
    return out


def shared_fields():
    text = (SRC / 'core' / 'shared.lua').read_text(encoding='utf-8')
    m = re.search(r"local\s+FIELDS\s*=\s*\{(.*?)\n\}", text, re.S)
    if not m:
        return {}
    out = {}
    for line in m.group(1).splitlines():
        mm = re.match(r"\s*([A-Za-z_]\w*)\s*=\s*\{([^}]*)\}", line)
        if mm:
            out[mm.group(1)] = set(re.findall(r'"([A-Za-z_][A-Za-z0-9_]*)"', mm.group(2)))
    return out


def shared_unknown():
    fields = shared_fields()
    top_ok = set(fields) | {'services'}
    bad = []
    for f in sorted(list(SRC.rglob('*.lua')) + [ROOT / 'main.lua']):
        if f == SRC / 'core' / 'shared.lua':
            continue
        rel = f.relative_to(ROOT)
        for i, line in enumerate(f.read_text(encoding='utf-8').splitlines(), 1):
            if line.lstrip().startswith('--'):
                continue
            for name in SHARED_FIELD_RE.findall(line):
                if name not in top_ok:
                    bad.append(f'{rel}:{i}: SHARED.{name}（顶层只允许 services/runtime/session/tasks/hooks）')
            for ns, member in SHARED_MEMBER_RE.findall(line):
                if ns in fields and member not in fields[ns] and member not in SHARED_METHODS:
                    bad.append(f'{rel}:{i}: SHARED.{ns}.{member}（未在 shared.lua FIELDS.{ns} 登记）')
    return bad


def shared_alias_writes():
    bad = []
    for f in sorted(list(SRC.rglob('*.lua')) + [ROOT / 'main.lua']):
        if f == SRC / 'core' / 'shared.lua':
            continue
        rel = f.relative_to(ROOT)
        aliases = {}
        for i, line in enumerate(f.read_text(encoding='utf-8').splitlines(), 1):
            if line.lstrip().startswith('--'):
                continue
            for name, member in SHARED_ALIAS_DECL_RE.findall(line):
                if name == 'SHARED':
                    continue
                # 只跟踪指向 SHARED 顶层或命名空间对象的别名；指向具体字段对象（如 job）的局部变量是正常用法。
                if not member or member in shared_fields():
                    aliases[name] = member or '__shared__'
            for var, field in SHARED_WRITE_RE.findall(line):
                if var in aliases and field not in ('clear',):
                    bad.append(f'{rel}:{i}: {var}.{field} = ...（禁止经 SHARED 本地别名写入）')
    return bad

# R7：函数起点与长度
FUNC_START_RE = re.compile(r'^(\s*)(?:local\s+)?function\s+([\w.:]+)\s*\(')
R7_CAP = 700
R7_SLACK = 20


def function_lengths(text):
    """用词法扫描配对 function/if/for/while/do/repeat 与 end，量出函数占几行。
    缩进配对在「函数里再定义函数 + 同缩进 if」时会错位，所以这里按关键字配平。"""
    out = {}
    stack = []
    want_do = []          # for/while 自带 do，不能重复计一层
    i, n, line = 0, len(text), 1
    while i < n:
        c = text[i]
        if c == '\n':
            line += 1
            i += 1
            continue
        if c == '-' and text.startswith('--', i):
            m = re.match(r'--\[(=*)\[', text[i:])
            if m:
                eq = m.group(1)
                end = text.find(']' + eq + ']', i)
                end = n if end < 0 else end
                line += text.count('\n', i, end)
                i = end + len(eq) + 2
            else:
                j = text.find('\n', i)
                i = n if j < 0 else j
            continue
        if c in '"\'':
            j = i + 1
            while j < n:
                if text[j] == '\\':
                    j += 2
                    continue
                if text[j] == c:
                    j += 1
                    break
                if text[j] == '\n':
                    line += 1
                j += 1
            i = j
            continue
        m = re.match(r'\[(=*)\[', text[i:])
        if m:
            eq = m.group(1)
            end = text.find(']' + eq + ']', i)
            end = n if end < 0 else end
            line += text.count('\n', i, end)
            i = end + len(eq) + 2
            continue
        m = re.match(r'[A-Za-z_]\w*', text[i:])
        if not m:
            i += 1
            continue
        word = m.group(0)
        i += m.end()
        if word == 'function':
            j = i
            while j < n and text[j] in ' \t\r\n':
                if text[j] == '\n':
                    line += 1
                j += 1
            nm = re.match(r'[A-Za-z_][\w.:]*', text[j:])
            stack.append(['function', line, nm.group(0) if nm else None])
        elif word in ('if', 'repeat'):
            stack.append([word, line, None])
        elif word in ('for', 'while'):
            stack.append([word, line, None])
            want_do.append(word)
        elif word == 'do':
            if want_do:
                want_do.pop()      # for/while 自带的那层 do，已经算过了
            else:
                stack.append(['do', line, None])
        elif word == 'end':
            if not stack:
                continue
            kind, start, name = stack.pop()
            if kind == 'function':
                out[name or 'anonymous'] = line - start + 1
        elif word == 'until':
            if stack and stack[-1][0] == 'repeat':
                stack.pop()
    return out



def scan():
    calls = {}
    full_calls = []
    full_mode_calls = []
    cross_feature = {}
    pcall_count = 0
    err_literals = []
    err_as_text = []
    schedules = {}
    bare_globals = []
    funcs = {}
    for f in sorted(SRC.rglob('*.lua')):
        rel = str(f.relative_to(ROOT)).replace('\\', '/')
        text = f.read_text(encoding='utf-8', errors='replace')
        lines = text.splitlines()
        # R6 需要先知道本文件声明过哪些 local（含前置声明）
        declared = set()
        for m in LOCAL_DECL_RE.finditer(text):
            for name in m.group(1).split(','):
                name = name.strip()
                if re.match(r'^[A-Za-z_]\w*$', name):
                    declared.add(name)
        for i, line in enumerate(lines, 1):
            if line.lstrip().startswith('--'):
                continue
            code = line
            if 'UIManager' in code and 'setDirty' in code:
                m = CALL_RE.search(code)
                if m:
                    key = rel + '|' + re.sub(r'\s+', '', m.group(1))
                    calls[key] = calls.get(key, 0) + 1
                    if '"full"' in m.group(1) and rel != 'xread/uikit/repaint.lua':
                        full_calls.append(f'{rel}:{i}: {line.strip()}')
                    if 'Repaint.full_mode' in m.group(1) and rel != 'xread/uikit/repaint.lua':
                        full_mode_calls.append(f'{rel}:{i}: {line.strip()}')
            # 0.6.230：R3 只统计进包代码。dev/ 是测试夹具与验收 flow，
            # 打包时整目录排除，把它们的 pcall 计入棘轮会让「加测试」误判成「加崩溃兜底」。
            if 'pcall(' in code and rel != 'xread/core/err.lua' and not rel.startswith('dev/'):
                pcall_count += 1
            # R4（0.6.260）：错误号不得当用户消息
            if not rel.startswith('dev/') and rel != 'xread/core/err.lua':
                if ERR_ID_LITERAL_RE.search(line):
                    err_literals.append(f'{rel}:{i}: {line.strip()}')
                if ERR_ID_VAR_RE.search(line) and UI_TEXT_HINT_RE.search(line):
                    err_as_text.append(f'{rel}:{i}: {line.strip()}')
            if rel.startswith('xread/feature/feature_') and 'require' in code:
                for m in REQUIRE_RE.finditer(code):
                    key = rel + '|' + m.group(0)
                    cross_feature[key] = cross_feature.get(key, 0) + 1
            # R5（0.6.261）：裸 scheduleIn 只许在已有的轮询/定时器骨架里
            if SCHEDULE_RE.search(code) and not rel.startswith('dev/'):
                schedules[rel] = schedules.get(rel, 0) + 1
            # R6（0.6.261）：顶层裸赋值
            if not rel.startswith('dev/') and line[:1] not in ('', ' ', '\t', '-'):
                m = GLOBAL_ASSIGN_RE.match(line)
                if m and m.group(1) not in declared:
                    bare_globals.append(f'{rel}:{i}: {line.strip()}')
        for name, ln in function_lengths(text).items():
            if ln >= R7_CAP:
                funcs[f'{rel}|{name}'] = ln
    return (calls, full_calls, full_mode_calls, cross_feature, pcall_count,
            err_literals, err_as_text, schedules, bare_globals, funcs)


def main():
    (calls, full_calls, full_mode_calls, cross, pcall_count,
     err_literals, err_as_text, schedules, bare_globals, funcs) = scan()
    if '--update' in sys.argv:
        data = {'note': 'v0.6.204 存量基线：只允许减少，不允许增加',
                'setDirty_calls': calls, 'cross_feature_requires': cross,
                'pcall_count': pcall_count, 'full_mode_calls': len(full_mode_calls),
                'schedule_in': schedules, 'r7_cap': R7_CAP, 'r7_slack': R7_SLACK,
                'long_functions': funcs}
        BASELINE.write_text(json.dumps(data, ensure_ascii=False, indent=1, sort_keys=True), encoding='utf-8')
        print(f'baseline written: setDirty={sum(calls.values())} cross_feature={sum(cross.values())} '
              f'full_mode={len(full_mode_calls)} schedule_in={sum(schedules.values())} '
              f'long_functions={len(funcs)}')
        return 0

    base = json.loads(BASELINE.read_text(encoding='utf-8')) if BASELINE.exists() else {}
    b_calls = base.get('setDirty_calls', {})
    b_cross = base.get('cross_feature_requires', {})
    b_pcall = base.get('pcall_count', 0)
    b_full_mode = base.get('full_mode_calls', 0)
    b_sched = base.get('schedule_in', {})
    b_funcs = base.get('long_functions', {})

    fails = []
    for key, n in calls.items():
        if n > b_calls.get(key, 0):
            fails.append(f'R1 新增直呼 setDirty: {key} (now {n}, baseline {b_calls.get(key, 0)})')
    for line in full_calls:
        fails.append(f'R1a 禁止裸 "full"（请用 Repaint.setDirty）: {line}')
    if len(full_mode_calls) > b_full_mode:
        fails.append(f'R1b 新增 setDirty(..., Repaint.full_mode()) 直呼: now {len(full_mode_calls)}, baseline {b_full_mode}')
        for line in full_mode_calls:
            fails.append(f'  - {line}')
    for key, n in cross.items():
        if n > b_cross.get(key, 0):
            fails.append(f'R2 新增 feature 互 require: {key} (now {n}, baseline {b_cross.get(key, 0)})')

    if pcall_count > b_pcall:
        fails.append(f'R3 新增裸 pcall: now {pcall_count}, baseline {b_pcall}（请用 Err.safe）')
    if err_literals:
        fails.append(f'R4a 源码出现错误号字面量 {len(err_literals)} 处（错误号只能进日志，不能当用户消息）')
        fails.extend('  - ' + x for x in err_literals)
    if err_as_text:
        fails.append(f'R4b 把错误号拼进用户可见文本 {len(err_as_text)} 处（请用 Err.safe 的第三个返回值）')
        fails.extend('  - ' + x for x in err_as_text)
    for rel, n in schedules.items():
        if n > b_sched.get(rel, 0):
            fails.append(f'R5 新增裸 scheduleIn: {rel} (now {n}, baseline {b_sched.get(rel, 0)})'
                         f'（延时任务请用 core/timer 的 Timer.after，关页 Timer.cancel_prefix）')
    if bare_globals:
        fails.append(f'R6 顶层裸全局赋值 {len(bare_globals)} 处（先 local 声明，别往 _G 塞状态）')
        fails.extend('  - ' + x for x in bare_globals)
    slashes = slash_requires()
    if slashes:
        fails.append(f'R9 内部模块斜杠 require {len(slashes)} 处（会加载出第二份模块实例）')
        fails.extend('  - ' + x for x in slashes)
    guard_boiler = guard_boilerplate()
    if guard_boiler:
        fails.append(f'R10 手写 guard 样板 {len(guard_boiler)} 处'
                     f'（统一 local guard = Err.scope(tag, op).safe）')
        fails.extend('  - ' + x for x in guard_boiler)
    unknown_shared = shared_unknown()
    if unknown_shared:
        fails.append(f'R8 未登记的 SHARED 字段 {len(unknown_shared)} 处（先在 xread/core/shared.lua 登记）')
        fails.extend('  - ' + x for x in unknown_shared)
    alias_writes = shared_alias_writes()
    if alias_writes:
        fails.append(f'R8 经 SHARED 别名写入未登记字段 {len(alias_writes)} 处（改走显式对象方法）')
        fails.extend('  - ' + x for x in alias_writes)
    for key, ln in funcs.items():
        limit = b_funcs.get(key)
        if limit is None:
            fails.append(f'R7 新增巨型函数: {key} {ln} 行（>= {R7_CAP}，请拆分）')
        elif ln > limit + R7_SLACK:
            fails.append(f'R7 巨型函数变长: {key} now {ln}, baseline {limit}')
    if fails:
        print(f'FAIL: {len(fails)} violation(s)')
        for f in fails:
            print('  -', f)
        return 1
    print(f'OK: setDirty={sum(calls.values())} (baseline {sum(b_calls.values())}), '
          f'cross_feature={sum(cross.values())} (baseline {sum(b_cross.values())}), '
          f'raw_full=0, raw_full_mode={len(full_mode_calls)} (baseline {b_full_mode}), '
          f'pcall={pcall_count} (baseline {b_pcall}), '
          f'err_id_as_text={len(err_literals) + len(err_as_text)} (must be 0), '
          f'schedule_in={sum(schedules.values())} (baseline {sum(b_sched.values())}), '
          f'bare_global={len(bare_globals)} (must be 0), '
          f'long_functions={len(funcs)} (baseline {len(b_funcs)}), '
          f'shared_unknown={len(shared_unknown())} (must be 0), '
          f'shared_alias_writes={len(shared_alias_writes())} (must be 0), '
          f'slash_require={len(slash_requires())} (must be 0), '
          f'guard_boilerplate={len(guard_boiler)} (must be 0)')
    return 0


if __name__ == '__main__':
    sys.exit(main())
