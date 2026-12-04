#!/usr/bin/env python3
"""从 STIX Two Math 字体提取符号键帽 SVG。

用法：python3 scripts/extract-symbol-svgs.py
输出：frontend/src/symbolSvgs.ts（SYMBOL_SVGS: 字符 -> SVG path d）

口径（2026-12-04，SVG 键帽定案）：
- 只做手标偏移表 NUDGE_EM 里那 19 个光学居中有问题的符号；
  数字、希腊字母、+−×÷=()[] 这类本来就居中的仍走文字，不动。
- 全部字形用同一缩放（1em = 76），每个字形的包围盒中心定死在
  viewBox (50, 50)；不再逐字调偏移、不再运行时测量。
- 键帽只负责显示，点按仍插入原 Unicode 字符（snippet 不变）。
- 缺字形时用 SUBSTITUTE 里的近形字轮廓代替显示
  （'，' 全角逗号 STIX 里没有，用半角 ',' 的轮廓）。
"""
import re
import sys
from fontTools.ttLib import TTFont
from fontTools.pens.boundsPen import BoundsPen
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
from fontTools.misc.transform import Transform

FONT = 'frontend/public/fonts/STIXTwoMath.woff2'
OUT = 'frontend/src/symbolSvgs.ts'

# 手标表 NUDGE_EM 那 19 个（2026-11-28 五轮标定 + iPhone 实测的问题符号）
CHARS = list('，._·%!∠°^∪∩∨∧∇∂∀⊥♀♂')
SUBSTITUTE = {'，': ','}
SCALE = 76  # 1em 在 100 宽 viewBox 里占 76，上下各留 12


def round_path(d: str) -> str:
    """路径坐标保留 1 位小数，省体积、去浮点噪声。"""
    def repl(m):
        v = float(m.group(0))
        s = f'{v:.1f}'
        return s[:-2] if s.endswith('.0') else s
    return re.sub(r'-?\d+\.\d+|-?\d+', repl, d)


def main() -> None:
    font = TTFont(FONT)
    upm = font['head'].unitsPerEm
    cmap = font.getBestCmap()
    glyph_set = font.getGlyphSet()
    s = SCALE / upm
    out = {}
    for ch in CHARS:
        src = SUBSTITUTE.get(ch, ch)
        name = cmap.get(ord(src))
        if not name:
            print(f'MISSING glyph for {ch!r} (via {src!r})', file=sys.stderr)
            sys.exit(1)
        bp = BoundsPen(glyph_set)
        glyph_set[name].draw(bp)
        if bp.bounds is None:
            print(f'EMPTY glyph for {ch!r} ({name})', file=sys.stderr)
            sys.exit(1)
        x_min, y_min, x_max, y_max = bp.bounds
        cx = (x_min + x_max) / 2
        cy = (y_min + y_max) / 2
        tr = Transform(s, 0, 0, -s, 50 - cx * s, 50 + cy * s)
        svg_pen = SVGPathPen(glyph_set)
        pen = TransformPen(svg_pen, tr)
        glyph_set[name].draw(pen)
        d = round_path(svg_pen.getCommands())
        if not d:
            print(f'EMPTY path for {ch!r} ({name})', file=sys.stderr)
            sys.exit(1)
        # 自检：变换后的真实墨框（BoundsPen 算曲线极值，不含控制点超调）
        # 中心应精确落在 (50,50)，尺寸不超过 viewBox
        bp2 = BoundsPen(glyph_set)
        glyph_set[name].draw(TransformPen(bp2, tr))
        x0, y0, x1, y1 = bp2.bounds
        w, h = x1 - x0, y1 - y0
        ccx, ccy = (x0 + x1) / 2, (y0 + y1) / 2
        assert abs(ccx - 50) < 0.6 and abs(ccy - 50) < 0.6, f'{ch!r} center off: {(ccx, ccy)}'
        assert w <= 100 and h <= 100, f'{ch!r} too big: {(w, h)}'
        print(f'{ch!r} via {src!r} ({name}): bbox {w:.1f}x{h:.1f} @({ccx:.1f},{ccy:.1f}) path {len(d)} chars')
        out[ch] = d
    lines = [
        '// 符号键帽 SVG：从 STIX Two Math 字体提取的字形轮廓（frontend/public/fonts/STIXTwoMath.woff2）。',
        '// 生成脚本：scripts/extract-symbol-svgs.py（python3 scripts/extract-symbol-svgs.py）。',
        '// 口径：全部字形用同一缩放（1em = 76），每个字形的包围盒中心定死在 viewBox (50, 50)；',
        '// 键帽只负责显示，点按仍插入原 Unicode 字符（snippet 不变）。',
        '// 手标偏移表（NUDGE_EM）与运行时测量已随 SVG 键帽退役，不再调偏移。',
        '',
        "export const SYMBOL_VIEWBOX = '0 0 100 100'",
        '',
        'export const SYMBOL_SVGS: Record<string, string> = {',
    ]
    for ch in CHARS:
        lines.append(f"  {ch!r}: {out[ch]!r},")
    lines.append('}')
    lines.append('')
    with open(OUT, 'w', encoding='utf-8') as f:
        f.write('\n'.join(lines))
    print(f'wrote {OUT} ({len(out)} symbols)')


if __name__ == '__main__':
    main()
