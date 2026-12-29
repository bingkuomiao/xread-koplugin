#!/bin/bash
# TC-339 0.8.128 账号保存后首页昵称即时刷新 / 登录失败提示修复 / Wi-Fi 图标点击不弹窗
CASE_ID="339_08128_account_wifi_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-339 0.8.128 账号昵称/登录失败/Wi-Fi 无弹窗契约"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return C.read_text(rel, plugin)

meta = read("_meta")
version = meta.split('version = "')[1].split('"')[0]
assert tuple(int(x) for x in version.split(".")) >= (0, 8, 128), f"版本号低于 0.8.128：{version}"

# 1) 账号管理/设置保存后：原地刷新首页顶栏昵称（昵称优先、空则账号名、再兜底书友）
home = read("home/home_screen")
for token in (
    "api.accountDisplayName = function(self)",
    "api.refreshHomeAccountName = function(self)",
    "view:updateHeader({ account_name = api.accountDisplayName(self) })",
    "MiuiHome.update_header({ account_name = api.accountDisplayName(self) })",
    "local nickname = api.accountDisplayName(self)",
    'self._auth_invalid and _("未登录")',
):
    assert token in home, "首页昵称即时刷新缺关键步骤: " + token
acct = read("menus/account")
assert "Shared.services.home.refreshHomeAccountName" in acct, "账号管理保存未调用顶栏昵称即时刷新"
assert "Shared.services.home.refreshHomeIfOpen(self)" in acct, "账号管理缺少整页重建回退"
st = read("menus/settings")
assert "SHARED.services.home.refreshHomeAccountName" in st, "设置页保存未调用顶栏昵称即时刷新"

# 2) 账号密码错误：修复未定义 strip_error_prefix 导致失败回调中断、静默无报错
bk = read("net/backend")
assert "local function strip_error_prefix(text)" in bk, "缺少登录失败前缀清洗函数定义"
fail = bk[bk.index("if not ok then", bk.index("local function on_login(ok, data_or_err)")):]
fail = fail[:fail.index("local data = type(data_or_err) == \"table\"")]
for token in (
    'title = _("登录失败")',
    'msg = _("账号已保存，登录失败，请检查用户名或密码")',
    "self._auth_invalid = true",
    'api.pushConnStatus(self, false, _("未登录"))',
):
    assert token in fail, "账号保存后登录失败提示缺关键步骤: " + token
assert 'api.refreshConnStatus(self, "login_fail")' not in bk, "登录失败仍会探活把顶栏刷回已连接"
assert "if self._auth_invalid then" in bk, "认证失效后顶栏未阻止探活覆盖为已连接"
assert 'text, ready = _("未登录"), false' in read("home/home_ticker"), "首页心跳探活会覆盖未登录状态"

# 3) Wi-Fi 图标点击不弹窗（首页 + 正文顶栏）
assert "on_wifi = function() end" in home and "env.Ctx.WifiInfo.show()" not in home, \
    "首页 Wi-Fi 仍会弹 Wi-Fi 信息窗"
qp = read("reader/quick_panel")
assert "wifi_callback = function() end" in qp and "WifiInfo.show()" not in qp, \
    "正文 Wi-Fi 仍会弹 Wi-Fi 信息窗"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("home/home_screen", "menus/account", "menus/settings", "reader/quick_panel", "net/backend"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(rel, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, f"语法错误 {rel}: {p.stderr}"
print("08128_account_wifi_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.128 账号昵称/登录失败/Wi-Fi 无弹窗静态契约未通过"

case_finish