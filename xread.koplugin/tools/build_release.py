#!/usr/bin/env python3
"""xread.koplugin 可复现发布构建（0.6.207）

同一份源码 + 同一个 --stamp，任意机器、任意次数构建出的 tar.gz / zip
字节级一致（md5 相同）。做法的三个要点：
  · 条目按相对路径排序（与文件系统遍历顺序无关）
  · 所有条目 mtime 固定（tar 条目 0，zip 用 stamp 解析出的时间）
  · gzip 头 mtime 固定为 0（Python 默认会写当前时间）
另外 uid/gid=0、权限 0644，避免打包者身份影响结果。

用法：
  python3 tools/build_release.py --out /tmp/out --stamp 20261205-1700
  python3 tools/build_release.py --out /tmp/out --verify   # 连打两次比对 md5
  SOURCE_DATE_EPOCH=1796450000 python3 tools/build_release.py --out /tmp/out
"""
import argparse
import gzip
import hashlib
import io
import os
import sys
import tarfile
import time
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def md5(path):
    h = hashlib.md5()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def read_version():
    text = open(os.path.join(ROOT, "_meta.lua"), encoding="utf-8").read()
    m = __import__("re").search(r'version\s*=\s*"([^"]+)"', text)
    if not m:
        sys.exit("_meta.lua 里没有 version")
    return m.group(1)


def graft(base, prefix, exclude_dev=False):
    out = []
    for dp, dn, fn in os.walk(base):
        dn.sort()
        for f in sorted(fn):
            p = os.path.join(dp, f)
            rel = os.path.relpath(p, base).replace(os.sep, "/")
            # 0.6.211：xread/dev/ 是验收 flow 等开发资产，不进生产包。
            if exclude_dev and rel.startswith("dev/"):
                continue
            out.append((p, prefix + "/" + rel))
    out.sort(key=lambda x: x[1])
    return out


def build(out_dir, version, stamp, tests_dir=None):
    os.makedirs(out_dir, exist_ok=True)
    base = "xread.koplugin_v%s_%s" % (version, stamp)
    tar_path = os.path.join(out_dir, base + ".tar.gz")
    zip_path = os.path.join(out_dir, base + ".zip")

    # --- tar.gz（gzip 头 mtime=0）---
    raw = io.BytesIO()
    with tarfile.open(fileobj=raw, mode="w") as tf:
        for p, arc in graft(ROOT, "xread.koplugin", exclude_dev=True):
            ti = tarfile.TarInfo(arc)
            ti.size = os.stat(p).st_size
            ti.mtime = 0
            ti.uid = ti.gid = 0
            ti.uname = ti.gname = "root"
            ti.mode = 0o644
            with open(p, "rb") as fh:
                tf.addfile(ti, fh)
    with open(tar_path, "wb") as f:
        with gzip.GzipFile(filename="", mode="wb", fileobj=f, mtime=0) as gz:
            gz.write(raw.getvalue())

    # --- zip ---
    entries = graft(ROOT, "xread.koplugin", exclude_dev=True)
    if tests_dir and os.path.isdir(tests_dir):
        for p, arc in graft(tests_dir, "tests"):
            if "/reports/" in arc + "/":
                continue
            entries.append((p, arc))
    entries.sort(key=lambda x: x[1])
    zt = stamp_time(stamp)
    with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
        for p, arc in entries:
            zi = zipfile.ZipInfo(arc, date_time=zt)
            zi.external_attr = 0o644 << 16
            zi.compress_type = zipfile.ZIP_DEFLATED
            with open(p, "rb") as fh:
                zf.writestr(zi, fh.read())
    return tar_path, zip_path


def stamp_time(stamp):
    try:
        t = time.strptime(stamp, "%Y%m%d-%H%M")
        return (t.tm_year, t.tm_mon, t.tm_mday, t.tm_hour, t.tm_min, t.tm_sec)
    except Exception:
        epoch = int(os.getenv("SOURCE_DATE_EPOCH", "0") or 0)
        t = time.gmtime(epoch or 0)
        return (t.tm_year, t.tm_mon, t.tm_mday, t.tm_hour, t.tm_min, t.tm_sec)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True)
    ap.add_argument("--stamp", default=time.strftime("%Y%m%d-%H%M"))
    ap.add_argument("--tests", default=None, help="可选：把 tests 目录一起放进 zip")
    ap.add_argument("--verify", action="store_true", help="连打两次并比对 md5")
    args = ap.parse_args()
    version = read_version()

    if args.verify:
        t1, z1 = build(args.out + "/v1", version, args.stamp, args.tests)
        t2, z2 = build(args.out + "/v2", version, args.stamp, args.tests)
        same = md5(t1) == md5(t2) and md5(z1) == md5(z2)
        print("tar1", md5(t1), "tar2", md5(t2))
        print("zip1", md5(z1), "zip2", md5(z2))
        print("REPRODUCIBLE" if same else "NOT_REPRODUCIBLE")
        sys.exit(0 if same else 1)

    tar_path, zip_path = build(args.out, version, args.stamp, args.tests)
    print("TAR", os.path.getsize(tar_path), md5(tar_path), tar_path)
    print("ZIP", os.path.getsize(zip_path), md5(zip_path), zip_path)


if __name__ == "__main__":
    main()
