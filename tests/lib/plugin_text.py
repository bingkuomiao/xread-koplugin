"""测试侧读取插件源码的小工具（0.7.3）。

0.7.2 把 1,458 行的 feature_book_cache.lua 拆成 xread/feature/cache/ 下五个模块，
入口只剩 30 行装配代码。此前有 8 个用例直接读那「一个文件」并断言内容（预取上限、
页脚补画、加载牌入口、Poll.every 落点、guard 定义…），拆完读到的是空壳——用例失败
但产品没坏，属于断言绑死了文件位置。

cache_domain(root) 把装配入口与 cache/ 下所有模块按文件名拼成一份文本：断言照旧写，
不必知道某段代码这次落在哪个模块里。结构可以继续拆，契约只认行为。
"""
from pathlib import Path


def cache_domain(root):
    """返回 feature_book_cache.lua + feature/cache/*.lua 的合并文本。"""
    d = Path(root) / "xread" / "feature"
    files = [d / "feature_book_cache.lua"]
    cdir = d / "cache"
    if cdir.is_dir():
        files += sorted(cdir.glob("*.lua"))
    return "\n".join(p.read_text(encoding="utf-8") for p in files if p.exists())


def with_lib(root):
    """把 tests/lib 放进 sys.path，供用例 `from plugin_text import ...`。"""
    import sys
    p = Path(root).parent / "tests" / "lib"
    if str(p) not in sys.path:
        sys.path.insert(0, str(p))
    return p
