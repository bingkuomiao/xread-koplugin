"""xread 测试契约路径解析器。

测试不再把生产文件路径当作物理位置硬编码：tests/contracts/paths.json 维护
「稳定契约 ID -> 当前生产相对路径」映射，读文件/拼路径统一走本模块。
模块搬迁或重命名时只需更新清单值，历史用例继续按稳定 ID 找到新位置。
"""
import json
import os
from pathlib import Path

_HERE = Path(__file__).resolve().parent
_TESTS = _HERE.parent
_ROOT = _TESTS.parent
MANIFEST_PATH = _TESTS / "contracts" / "paths.json"


def load_modules(path=None):
    data = json.loads(Path(path or MANIFEST_PATH).read_text(encoding="utf-8"))
    return dict(data.get("modules") or {})


MODULES = load_modules()


def plugin_dir(base=None):
    if base is None:
        cand = os.environ.get("XREAD_PLUGIN_SRC") or os.environ.get("PLUGIN_SRC")
        return Path(cand) if cand else _ROOT / "xread.koplugin"
    base = Path(base)
    if base.name == "xread.koplugin":
        return base
    if (base / "xread").is_dir() and (base / "_meta.lua").exists():
        return base
    cand = base / "xread.koplugin"
    if cand.is_dir():
        return cand
    return base


def normalize_key(key):
    s = str(key).replace("\\", "/").strip()
    while s.startswith("./"):
        s = s[2:]
    if s.startswith("xread/"):
        s = s[len("xread/"):]
    if s in ("main.lua", "_meta.lua"):
        return s[:-4]
    if s.endswith(".lua"):
        s = s[:-4]
    return s


def is_module_key(key, modules=None):
    mods = MODULES if modules is None else modules
    s = str(key).replace("\\", "/").strip()
    if s in mods or s in mods.values():
        return True
    if s.startswith("xread/") or s in ("main.lua", "_meta.lua"):
        return True
    return normalize_key(s) in mods


def resolve_rel(key, modules=None):
    mods = MODULES if modules is None else modules
    s = str(key).replace("\\", "/").strip()
    while s.startswith("./"):
        s = s[2:]
    if s in mods.values():
        return s
    if s in mods:
        return mods[s]
    nk = normalize_key(s)
    if nk in mods:
        return mods[nk]
    return s


def resolve_path(key, base=None, modules=None):
    base_p = Path(base) if base is not None else plugin_dir()
    s = str(key).replace("\\", "/")
    if os.path.isabs(s):
        return Path(s)
    if is_module_key(s, modules):
        return plugin_dir(base_p) / resolve_rel(s, modules)
    return base_p / s


_COMPANIONS = {
    "xread/reader/reader_toolbar_ui.lua": ("xread/reader/quick_panel.lua",),
    "xread/uikit/dialog_card.lua": ("xread/uikit/ui_common.lua",),
    "xread/book/catalog_view.lua": ("xread/book/catalog_view_pages.lua",),
}
def read_text(key, base=None, encoding="utf-8", errors=None):
    kw = {"encoding": encoding}
    if errors:
        kw["errors"] = errors
    text = resolve_path(key, base).read_text(**kw)
    rel = str(key).replace("\\", "/").lstrip("./")
    pd = plugin_dir(base)
    for comp in _COMPANIONS.get(rel, ()):
        cp = pd / comp
        if cp.is_file():
            text += "\n" + cp.read_text(**kw)
    return text


def exists(key, base=None, modules=None):
    return resolve_path(key, base, modules).is_file()


def line_count(key, base=None):
    return len(read_text(key, base).splitlines())


def module_files(plugin=None):
    base = plugin_dir(plugin)
    return sorted(base / rel for rel in MODULES.values())