"""xread 测试契约基线读取器。

版本号从 xread.koplugin/_meta.lua 读取；架构棘轮阈值统一来自 tests/baseline.json。
测试脚本通过 common.sh 导出的 XREAD_* 环境变量或直接 import 本模块获取，禁止再手写版本/阈值。
"""
import json
import os
import re
from pathlib import Path

_HERE = Path(__file__).resolve().parent
_TESTS = _HERE.parent
_ROOT = _TESTS.parent


def _plugin_dir():
    cand = os.environ.get("XREAD_PLUGIN_SRC") or os.environ.get("PLUGIN_SRC")
    if cand:
        return Path(cand)
    return _ROOT / "xread.koplugin"


def _read_version():
    meta = (_plugin_dir() / "_meta.lua").read_text(encoding="utf-8")
    m = re.search(r'version\s*=\s*"([^"]+)"', meta)
    if not m:
        raise RuntimeError("_meta.lua 缺少 version 字段")
    return m.group(1)


VERSION = _read_version()
VERSION_LINE = 'version = "%s"' % VERSION
BASELINE = json.loads((_TESTS / "baseline.json").read_text(encoding="utf-8"))