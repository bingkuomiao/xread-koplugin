# 逐屏像素比对：排除内容噪声，只比排版/字形
#
# 被排除的东西分三类（都属于「跨次运行必然不同」或「本批不该变」以外的内容）：
#   1. 时钟：右上角小钟 + 卡片里的「20:00」，每次跑都不一样
#   2. 顶栏右侧：连接状态 / 电量
#   3. 首页书架网格：顺序按阅读时间轮转，同一份代码两次跑顺序也会变
#      （已实测：旧码连跑两次差 24.8 万像素，所以整屏比对这个区域没有意义）
# 对 about / more 这类「弹窗」屏，只比弹窗矩形内的像素——它才是这两条流要验的东西，
# 弹窗外的首页背景会因为上面的书架顺序变化而整片不同。
import sys, os
from PIL import Image, ImageChops
import numpy as np

CLOCK = [(520, 95, 1072, 210), (600, 0, 1072, 70)]
SHELF = (0, 830, 1072, 1448)

# 每屏：drop = 屏蔽矩形；keep = 只保留这些矩形（弹窗屏用）
RULES = {
    'home':     dict(drop=CLOCK + [SHELF]),
    'hero':     dict(drop=CLOCK),
    'shelf':    dict(drop=CLOCK),
    'settings': dict(drop=CLOCK),
    'stats':    dict(drop=CLOCK),
    'panel':    dict(drop=CLOCK),
    'about':    dict(keep=[(168, 335, 902, 1032)]),
    'more':     dict(keep=[(168, 335, 902, 1032)]),
}

def diff(a_path, b_path, rule, out_path=None):
    a = Image.open(a_path).convert('L')
    b = Image.open(b_path).convert('L')
    if a.size != b.size:
        return None, (0, 0, 0, 0)
    if a.size != b.size:
        return None, (0, 0, 0, 0)
    d = np.array(ImageChops.difference(a, b), dtype=np.int16)
    for (x0, y0, x1, y1) in rule.get('drop', []):
        d[max(0, y0):y1, max(0, x0):x1] = 0
    keeps = rule.get('keep')
    if keeps:
        mask = np.zeros_like(d, dtype=bool)
        for (x0, y0, x1, y1) in keeps:
            mask[max(0, y0):y1, max(0, x0):x1] = True
        d[~mask] = 0
    n = int((d > 0).sum())
    bbox = (0, 0, 0, 0)
    if n:
        ys, xs = np.nonzero(d)
        bbox = (int(xs.min()), int(ys.min()), int(xs.max()), int(ys.max()))
    if out_path:
        Image.fromarray(np.clip(d, 0, 255).astype(np.uint8)).save(out_path)
    return n, bbox

if __name__ == '__main__':
    base, other = sys.argv[1], sys.argv[2]
    names = sys.argv[3:] or [f[:-4] for f in sorted(os.listdir(base)) if f.endswith('.png') and not f.startswith('.')]
    total = 0
    for n in names:
        pa, pb = os.path.join(base, n + '.png'), os.path.join(other, n + '.png')
        if not (os.path.exists(pa) and os.path.exists(pb)):
            print(f'{n:9s} MISSING'); continue
        cnt, bbox = diff(pa, pb, RULES.get(n, dict(drop=CLOCK)))
        total += (cnt or 0)
        print(f'{n:9s} ' + ('IDENTICAL' if cnt == 0 else f'DIFF {cnt} px bbox={bbox}'))
    print(f'TOTAL_DIFF_PIXELS={total}')
