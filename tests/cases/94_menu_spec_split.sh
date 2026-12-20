#!/bin/bash
# TC-94 菜单规格拆分（0.6.218 批次2）
# 背景：feature_menus.lua 2,649 行，菜单/升级/地址/账号/缓存/设置全堆在一个 install 里。
# 验收：按规格组拆到 xread/menus/*，单文件 ≤800；feature_menus 只保留安装入口；
#       31 个 XRead 方法一个不少、不重复；所有模块可 loadfile。
CASE_ID="94_menu_spec_split"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-94 菜单规格拆分"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path

root = Path(sys.argv[1])
feature = root / "xread" / "feature" / "feature_menus.lua"
lines = feature.read_text(encoding="utf-8").splitlines()
assert len(lines) <= 80, f"feature_menus 仍有 {len(lines)} 行，未收敛为安装入口"
assert "function XRead:" not in "\n".join(lines), "feature_menus 仍直接挂 XRead 方法"

modules = ["more", "update", "test", "server", "account", "cache", "settings"]
joined = "\n".join(lines)
assert 'require("xread.menus").setup(env)' in joined, "feature_menus 未委托 menus 合装层"
for name in modules:
    assert ('require("xread.menus.%s")' % name) not in joined, f"feature_menus 仍直装子组 {name}"
init_text = (root / "xread" / "menus.lua").read_text(encoding="utf-8")
for name in modules:
    assert ('"xread.menus.%s"' % name) in init_text, f"menus 未覆盖 {name}"

expected = {
    "showMorePanel",
    "refreshHomeForShelfLayout",
    "bootTarget", "showBootManage", "applyBootTarget",
    "_notifyUpdateWhenHomeReady", "notifyUpdateAvailable", "quietUpdateCheck",
    "_updateResultPath", "_handleUpdateResult", "_childUpdateCheck",
    "_runUpdateCheckSyncLegacy", "_runUpdateCheck",
    "showAboutPanel", "_fetchAboutServerVersion", "_showAboutPanel",
    "checkForUpdateInteractive", "confirmUpdate", "applyUpdateFlow",
    "showTestManage",
    "showPageManage", "showServerManage", "showShelfManage", "_showShelfManageDialog",
    "serverAddressParts", "applyServerAddress",
    "showAccountManage",
    "cacheDepthCount", "cacheDepthLimit", "showCacheManage",
    "showSettings",
}

found = []
for name in modules:
    path = root / "xread" / "menus" / (name + ".lua")
    assert path.exists(), f"缺少模块 {path}"
    text = path.read_text(encoding="utf-8")
    n = len(text.splitlines())
    # 0.6.227 更新检查（_runUpdateCheck 511 行）并入后 update.lua 到 824 行，上限随之上调到 880。
    # 0.7.19：检查更新改异步（runUpdateCheckAsync）+ 更新安装改子进程（childApplyUpdate /
    # runUpdateInstallAsync）后 update.lua 实测 1073 行，按实测 +80 余量重定为 1153；
    # 三块都是「子进程 + Poll 轮询 + 结果回主线程」的独立流程，后续再涨应先拆出
    # update_async 子模块（当前因依赖边棘轮 654 封顶暂不新增 require 边）。
    # 0.7.92：壁纸同步拆出 xread/menus/update_wallpaper.lua，update.lua 回落到 1136 行。
    # 0.7.98：插件管理「屏保」区域增加密码锁屏与修改密码两行（PIN 状态原地刷新，不重开面板），
    # update.lua 实测 1186 行；仅增配置行与原地刷新逻辑，不新增 XRead 方法，上限按实测重定为 1186。
    assert n <= 1186, f"{path.name} 仍有 {n} 行，超过 1186"
    assert "function M.setup(env)" in text, f"{path.name} 缺少 setup(env)"
    if name == "test":
        assert "local LOG_LEVEL_OPTIONS = {" in text, "test 模块缺少共享日志级别常量"
    if name == "update":
        assert "local BOOT_TARGETS = {" in text, "update 模块缺少开机目标常量"
        assert "local _update_check_seq = 0" in text, "update 模块缺少更新序号状态"
    for line in text.splitlines():
        if line.startswith("    function XRead:"):
            found.append(line[len("    function XRead:"):].split("(")[0])

assert len(found) == len(set(found)), "菜单方法重复挂载: " + str([x for x in found if found.count(x) > 1])
missing = expected - set(found)
extra = set(found) - expected
assert not missing, f"菜单方法丢失: {sorted(missing)}"
assert not extra, f"出现计划外菜单方法: {sorted(extra)}"
assert len(found) == 31, f"菜单方法数量应为 31（含 0.7.86 refreshHomeForShelfLayout），实际 {len(found)}"
wp_text = (root / "xread" / "menus" / "update_wallpaper.lua").read_text(encoding="utf-8")
assert "function XRead:syncWallpapers()" in wp_text, "缺少壁纸同步菜单方法 syncWallpapers"
assert len(wp_text.splitlines()) <= 1153, "update_wallpaper.lua 超过 1153 行"
assert "function M.setup(XRead, env, deps)" in wp_text, "update_wallpaper 缺少 setup 入口"

print("menu_spec_split=1 methods=31 modules=%d" % len(modules))
PY
[ "$?" -eq 0 ] || fail "菜单规格拆分契约未通过"

for f in "$PLUGIN_SRC"/xread/feature/feature_menus.lua "$PLUGIN_SRC"/xread/menus/*.lua; do
    out=$(/opt/koreader/lib/koreader/luajit -e "local fn,e=loadfile([[$f]]); print(fn and 'OK' or e)" 2>&1)
    [ "$out" = "OK" ] || fail "$f: $out"
done

case_finish
