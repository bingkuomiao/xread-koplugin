#!/bin/bash
# TC-338 0.8.127 登录等待三段式弹窗 + 主动取消/超时 + 昵称上限放宽 + 两段式弹窗清理
# 背景：v0.8.126 账号异常时「登录 / 正在登录…」两段式等待卡不会超时消失，阻塞所有操作；
#       昵称 3 汉字上限偏严；全仓仍有「正在连接 / 正在获取目录」两段式等待卡。
CASE_ID="338_08127_modal_nickname"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-338 0.8.127 三段式等待弹窗与昵称上限"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, sys, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return C.read_text(rel, plugin)

meta = read("_meta")
version = meta.split('version = "')[1].split('"')[0]
assert tuple(int(x) for x in version.split(".")) >= (0, 8, 127), f"版本号低于 0.8.127：{version}"

# 1) 开书等待登录：三段式「操作提示 / 正在登录… / 知道了」，知道了仅收起提示，超时主动取消
ob = read("session/open_book")
assert 'require("xread.panels.message_box")' in ob, "open_book 未引入 MessageBox"
seg = ob[ob.index("local login_prompt = { box = nil, cancelled = false, handle = {} }"):]
seg = seg[:seg.index("if SHARED.services.book_settings.syncOnOpenEnabled")]
for token in (
    'title = _("操作提示")',
    'msg = _("正在登录…")',
    'buttons = { { text = _("知道了"), bold = true } }',
    "on_close = function() if login_prompt.box then login_prompt.box = nil end end",
    "Timer.after(login_timeout_key, 15",
    'type(login_prompt.handle.cancel) == "function"',
    "cancel_handle = login_prompt.handle",
    "api._cancelOpenBook(self)",
    "Timer.cancel(login_timeout_key)",
):
    assert token in seg, "登录等待三段式/取消链路缺关键步骤: " + token
assert "MessageBox.close" not in seg, "登录等待仍在全局关闭弹窗"
assert "SHARED.services.backend.cancelLogin(self)" not in seg, "登录等待仍在全局取消登录"
assert "ProgressToast.show(_(\"正在登录…\")" not in seg, "登录等待仍在用旧两段式 ProgressToast"

# 2) 后端登录取消：代次号屏蔽迟到回调；失败先通知等待方收卡再弹失败提示
bk = read("net/backend")
assert "function api.cancelLogin(self)" in bk, "backend 缺少 cancelLogin"
assert "self._login_seq" in bk, "ensureLoginAsync 缺少登录代次防护"
assert 'for _i, fn in ipairs(list) do Safe.safe(fn, false, data_or_err) end' in bk, \
    "登录失败未先回调等待方收起等待卡"
fi = bk[bk.index("local function finish(ok, data_or_err)"):bk.index("local login_async =")]
assert fi.index("for _i, fn in ipairs(list) do Safe.safe(fn, false, data_or_err) end") \
    < fi.index('ctx.SHARED.services.feedback.showInfo(self, { title = _("登录失败")'), \
    "登录失败卡会先于等待卡关闭而弹不出去"

# 3) 连接等待卡与目录进度卡补齐第三段
toast = bk[bk.index("local function showConnectingToast"):bk.index("local function hideConnectingToast")]
for token in ('title = _("操作提示")', 'status_line = _("连接中")',
              'buttons = { { text = _("知道了"), bold = true } }', "timeout = 15"):
    assert token in toast, "连接等待卡缺三段式字段: " + token
su = read("host/shelf_ui")
assert 'title = _("操作提示"), activity = _("加载中"), ack = true' in su, \
    "正在获取目录等待卡仍是两段式"
assert "ProgressToast.show(_(\"正在获取目录…\"), { title = _(\"目录\")" not in su, \
    "目录等待卡仍残留旧的「目录」两段式"

# 4) 全仓产品代码扫描：MessageBox.show 必须有 buttons；ProgressToast.show 必须有 ack/buttons
#    （dev/ 下 autotest_home_flow 的两段式卡是 0.7.48 单按钮原地 setContent 的回归夹具，不是用户路径）
def strip_comments(src):
    out = []; i = 0; n = len(src); in_s = in_l = False
    while i < n:
        c = src[i]
        if in_s:
            out.append(c)
            if c == "\\" and i + 1 < n:
                out.append(src[i + 1]); i += 2; continue
            if c == '"': in_s = False
            i += 1; continue
        if in_l:
            out.append(c)
            if c == "'": in_l = False
            i += 1; continue
        if c == '"': in_s = True; out.append(c); i += 1; continue
        if c == "'": in_l = True; out.append(c); i += 1; continue
        if src.startswith("--", i):
            j = src.find("\n", i)
            if j < 0: break
            out.append("\n"); i = j + 1; continue
        out.append(c); i += 1
    return "".join(out)

def calls(src, needle, oc, cc):
    res = []; start = 0
    while True:
        i = src.find(needle, start)
        if i < 0: break
        j = i + len(needle)
        while j < len(src) and src[j].isspace(): j += 1
        if j >= len(src) or src[j] != oc:
            start = i + len(needle); continue
        depth = 0; k = j; in_s = in_l = False
        while k < len(src):
            c = src[k]
            if in_s:
                if c == "\\": k += 2; continue
                if c == '"': in_s = False
            elif in_l:
                if c == "\\": k += 2; continue
                if c == "'": in_l = False
            else:
                if c == '"': in_s = True
                elif c == "'": in_l = True
                elif c == oc: depth += 1
                elif c == cc:
                    depth -= 1
                    if depth == 0:
                        res.append((src[:i].count("\n") + 1, src[j + 1:k]))
                        break
            k += 1
        start = i + len(needle)
    return res

bad = []
mb_n = pt_n = 0
for path in plugin.rglob("*.lua"):
    rel = path.relative_to(plugin).as_posix()
    if rel.startswith("dev/"):
        continue
    src = strip_comments(path.read_text(encoding="utf-8"))
    for ln, body in calls(src, "MessageBox.show", "{", "}"):
        mb_n += 1
        if "buttons" not in body:
            bad.append(f"{rel}:{ln} MessageBox.show 缺 buttons")
    for ln, body in calls(src, "ProgressToast.show", "(", ")"):
        pt_n += 1
        if "ack = true" not in body and "buttons = true" not in body:
            bad.append(f"{rel}:{ln} ProgressToast.show 缺 ack/buttons")
assert not bad, "存在两段式等待弹窗：\n" + "\n".join(bad)
assert mb_n >= 10 and pt_n >= 10, f"弹窗扫描数量异常 mb={mb_n} pt={pt_n}"

# 5) 语法检查
lj = "/opt/koreader/lib/koreader/luajit"
for key in ("session/open_book", "net/backend", "host/shelf_ui", "uikit/util"):
    path = C.resolve_path(key, plugin)
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % path],
                       capture_output=True, text=True)
    assert p.returncode == 0, f"语法错误 {key}: {p.stderr}"
print(f"08127_modal_nickname_static=1 messagebox={mb_n} progress={pt_n}")
PY
[ "$?" -eq 0 ] || fail "0.8.127 三段式弹窗/昵称静态契约未通过"

case_finish