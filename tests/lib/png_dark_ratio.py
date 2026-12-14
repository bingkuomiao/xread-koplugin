#!/usr/bin/env python3
"""统计截图某条横带（按屏幕高度百分比）的深色像素占比。

用法: png_dark_ratio.py <png> <y_from_pct> <y_to_pct> [threshold] [x_from_pct] [x_to_pct]
  x_from/x_to 可选（0.7.7）：只统计横向某个百分比区间，跳过全屏牌两侧的黑色边框。
输出: band=y_from-y_to dark=<n> total=<n> dark_ratio=<float>
"""
import sys

from PIL import Image


def main():
    png = sys.argv[1]
    y0 = float(sys.argv[2]) / 100.0
    y1 = float(sys.argv[3]) / 100.0
    thr = int(sys.argv[4]) if len(sys.argv) > 4 else 200
    x0 = float(sys.argv[5]) / 100.0 if len(sys.argv) > 5 else 0.0
    x1 = float(sys.argv[6]) / 100.0 if len(sys.argv) > 6 else 1.0
    im = Image.open(png).convert("L")
    w, h = im.size
    top = max(0, int(h * y0))
    bottom = min(h, max(top + 1, int(h * y1)))
    left = max(0, int(w * x0))
    right = min(w, max(left + 1, int(w * x1)))
    band = im.crop((left, top, right, bottom))
    px = list(band.getdata())
    dark = sum(1 for p in px if p < thr)
    total = max(1, len(px))
    print("band=%s-%s dark=%d total=%d dark_ratio=%.6f"
          % (sys.argv[2], sys.argv[3], dark, total, dark / float(total)))


if __name__ == "__main__":
    main()
