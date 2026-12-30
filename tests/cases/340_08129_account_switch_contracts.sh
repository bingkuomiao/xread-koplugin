#!/bin/bash
# TC-340 0.8.129 账号/地址切换竞态、空书架首页、失败语义与连接状态契约
CASE_ID="340_08129_account_switch_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-340 0.8.129 账号切换全流程修复契约"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return C.read_text(rel, plugin)

meta = read("_meta")
version = meta.split('version = "')[1].split('"')[0]
assert tuple(int(x) for x in version.split(".")) >= (0, 8, 129), f"版本号低于 0.8.129：{version}"

bk = read("net/backend")
assert "local function login_error_is_auth_failure(err)" in bk, "缺少登录错误分类函数"
assert "api.currentAuthEpoch = current_auth_epoch" in bk and "api.isAuthEpoch = auth_epoch_is" in bk, "缺少认证代次读取接口"
sync = bk[bk.index("function api._syncCredentials"):bk.index("function api.testConnection")]
assert "api.cancelLogin(self)" in sync, "切号未取消旧异步登录"
assert "local seq = (tonumber(self._auth_seq) or 0) + 1" in sync, "切号未递增认证代次"
assert "local shelf_needs_clear" in sync and "reset_account_cache(self, SHARED)" in sync, "切号未在登录成功后清理旧缓存"
assert sync.index("reset_account_cache(self, SHARED)") > sync.index("local function on_login"), "旧书架在登录成功前就被清理"
assert "login_error_is_auth_failure(err_s)" in sync, "切号失败未区分认证失败与网络错误"
assert 'msg = _("无法连接后端，请检查网络或服务")' in sync, "网络/服务错误仍误报用户名或密码"
assert "self._auth_invalid = true" in sync and "self._auth_invalid = nil" in sync, "认证失效标记未按错误类型区分"
assert "api.clearBackendDown(self)" in sync and sync.index("api.clearBackendDown(self)") < sync.index("api.pushConnStatus(self, true)"), "登录成功未清后端冷却"
assert "api.pushConnStatus(self, nil)" in sync and "self._auth_switching" in sync, "切号开始未保持连接中状态"

ela = bk[bk.index("local function ensure_login_async"):bk.index("function api.cancelLogin")]
assert "local auth_seq = tonumber(self._auth_seq) or 0" in ela, "异步登录未捕获凭据代次"
assert "(tonumber(self._auth_seq) or 0) ~= auth_seq" in ela, "旧异步登录完成未校验代次"

flush = bk[bk.index("function api.flushConnStatus"):bk.index("function api.showBackendIssue")]
assert "if self._auth_switching then" in flush and "api.pushConnStatus(self, nil)" in flush, "切号期间关页补推会沿用旧连接状态"
ref = bk[bk.index("function api.refreshConnStatus"):bk.index("function api.flushConnStatus")]
assert "if self._auth_switching then" in ref and "api.pushConnStatus(self, nil)" in ref, "切号期间探活会覆盖连接中状态"

home = read("home/home_screen")
assert "api.showEmptyHome = function(self, page, refresh_mode)" in home, "缺少空书架首页入口"
assert "force_empty" in home and 'empty_text = _("书架暂时是空的")' in home, "空书架未渲染空首页"
assert 'SHARED.services.home.showEmptyHome(self, page)' in home, "冷加载空书架未进入空首页"
assert "if self._home_account_stale then return true end" in home, "切号后旧首页未标记过期"
assert "isAuthEpoch(self, show_epoch)" in home, "首页后台刷新未校验认证代次"
assert "local cold_epoch = SHARED.services.backend.currentAuthEpoch(self)" in home, "冷加载回调未捕获认证代次"

hs = read("feature/home_sync")
assert hs.count("isAuthEpoch(self, auth_epoch)") >= 2, "排序/进度同步回调未校验认证代次"
fh = read("feature/feature_home")
assert "isAuthEpoch(self, auth_epoch)" in fh, "最近阅读刷新回调未校验认证代次"
bs = read("book/bookshelf_view")
assert "isAuthEpoch(self, auth_epoch)" in bs, "书架后台刷新未校验认证代次"
cp = read("cache/cover_pipeline")
assert "isAuthEpoch(self, auth_epoch)" in cp, "封面重试书架回填未校验认证代次"

sv = read("menus/server")
assert 'local old_addr = tostring(SHARED.services.settings_log.getSetting(self, "address", "") or "")' in sv, "地址切换未记录旧地址"
assert "_syncCredentials(self, username, password, old_addr, true)" in sv, "仅改地址未走统一切号事务"
st = read("menus/settings")
assert 'address = tostring(SHARED.services.settings_log.getSetting(self, "address", "") or "")' in st, "设置草稿未记录地址基线"
assert "local old_address = draft.address or" in st, "设置关闭保存仍会把已保存的新地址当旧地址导致重复切号"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("net/backend", "home/home_screen", "menus/settings", "menus/server", "feature/home_sync",
            "feature/feature_home", "book/bookshelf_view", "cache/cover_pipeline", "feature/cache/remove"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(rel, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, f"语法错误 {rel}: {p.stderr}"
print("08129_account_switch_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.129 账号切换全流程契约未通过"

case_finish
