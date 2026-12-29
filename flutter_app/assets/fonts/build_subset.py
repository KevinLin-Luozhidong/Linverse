#!/usr/bin/env python3
"""重建 Linverse 内置字体子集（离线构建，不依赖 CDN）。

为什么内置：Flutter Web CanvasKit 无系统字体回退时，缺字会画黄色下划线/tofu；
大陆网络也不能依赖谷歌字体 CDN，所以把界面需要的字裁进 assets。

三套子集（pubspec 里三个 family，app_theme.dart 按顺序做 fallback 链）：
  1. NotoSansSC      源 Noto Sans CJK SC（系统 TTC 的 SC 面）
                     覆盖 lib 全部文案 + GB2312 一级+二级全部 6763 汉字
                     （一级只够静态文案，用户昵称/教材/AI 回答等动态文本会撞二级字）
                     + 希腊/数学/箭头/CJK 标点/全角等常用符号
  2. NotoSansIPA     源 Noto Sans（CJK 字体没有 IPA 音标字形）
                     覆盖 IPA 扩展区+间隔修饰符+组合附加符号全集、ℂℕℚℝℤ 等
  3. LinverseSymbols 源 DejaVu Sans（补 ∁ ⌫ 等前两套都没有的技术/数学符号）

源字体路径可用环境变量覆盖（默认本机系统字体）：
  NOTO_CJK_TTC / NOTO_CJK_BOLD_TTC / NOTO_SANS / NOTO_SANS_BOLD /
  DEJAVU_SANS / DEJAVU_SANS_BOLD
依赖：fonttools + brotli（pip install fonttools brotli）。

用法：python3 assets/fonts/build_subset.py [--verify-only]
验证：目标字符集（lib 文案+GB2312+IPA+符号，emoji 除外走系统彩色 emoji）
      必须是三套子集 cmap 并集的子集，缺字数打印且非 0 时退出码非 0。
许可：Noto 系列 SIL OFL 1.1；DejaVu 为宽松许可（可自由再分发/子集化）。
"""
import glob
import os
import unicodedata
import re
import sys

from fontTools import subset
from fontTools.ttLib import TTCollection, TTFont

HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.path.dirname(os.path.dirname(HERE))

# emoji 不进子集：单色字体画不了彩色 emoji，靠系统 emoji 字体回退
EMOJI_EXCLUDE = {0x1F389}  # 🎉 词典复习完成 toast

# 常用符号/标点区间（与各源字体 cmap 取交集，源里没有的不硬造）
SYMBOL_RANGES = [
    (0x0020, 0x007E),  # ASCII
    (0x00A0, 0x00FF),  # Latin-1 补充（æ ð þ ° ± × ÷ 等）
    (0x0100, 0x017F),  # Latin 扩展-A（ŋ 等）
    (0x0370, 0x03FF),  # 希腊字母（理科公式）
    (0x2000, 0x206F),  # 通用标点
    (0x2070, 0x209F),  # 上下标（ⁿ ₙ）
    (0x20A0, 0x20BF),  # 货币符号
    (0x2100, 0x214F),  # 字母类符号（℃ ℂ ℕ ℚ ℝ ℤ）
    (0x2190, 0x21FF),  # 箭头
    (0x2200, 0x22FF),  # 数学运算符（∁ ∈ ∑ √ ∞ ≠ ≤ ≥）
    (0x2300, 0x23FF),  # 杂项技术（⌫）
    (0x2460, 0x24FF),  # 带圈字符 ①②
    (0x25A0, 0x25FF),  # 几何图形 ▲●■
    (0x2600, 0x26FF),  # 杂项符号 ★☆☀
    (0x2700, 0x27BF),  # 装饰符号 ✓✔✕
    (0x3000, 0x303F),  # CJK 符号标点 。、【】
    (0xFE30, 0xFE6F),  # CJK 兼容形式
    (0xFF00, 0xFFEF),  # 全角/半角形式
]
IPA_RANGES = [
    (0x0250, 0x02AF),  # IPA 扩展 ɪ ə ʃ ʒ θ ð ŋ æ ɑ ɔ ʊ ʌ ɜ
    (0x02B0, 0x02FF),  # 间隔修饰符 ˈ ˌ ː ʰ
    (0x0300, 0x036F),  # 组合附加符号（鼻化/音节性等）
]


def expand(ranges):
    out = set()
    for lo, hi in ranges:
        out.update(range(lo, hi + 1))
    return out


def gb2312_hanzi():
    """GB2312 一级（区16-55）+ 二级（区56-87）全部汉字。"""
    out = set()
    for b1 in range(0xB0, 0xF8):
        for b2 in range(0xA1, 0xFF):
            try:
                s = bytes([b1, b2]).decode("gb2312")
            except UnicodeDecodeError:
                continue
            if len(s) == 1 and ord(s) >= 0x4E00:
                out.add(ord(s))
    return out


def lib_chars():
    """lib 全部 Dart 源码里的字符串字面量字符 + 全部非 ASCII 字符。"""
    chars = set()
    str_re = re.compile(
        r"'''(.*?)'''|\"\"\"(.*?)\"\"\"|'((?:\\.|[^'\\])*)'|\"((?:\\.|[^\"\\])*)\"",
        re.S,
    )
    for path in glob.glob(os.path.join(APP, "lib/**/*.dart"), recursive=True):
        src = open(path, encoding="utf-8").read()
        chars.update(ord(c) for c in src if ord(c) > 127)
        for m in str_re.finditer(src):
            s = next(g for g in m.groups() if g is not None)
            chars.update(ord(c) for c in s if ord(c) > 31)
    return chars


def assigned(chars):
    """去掉 Unicode 未分配码位（Cn）：没有字形可裁，也不该算缺字。"""
    return {c for c in chars if unicodedata.category(chr(c)) != "Cn"}


def target_charset():
    return (lib_chars() | gb2312_hanzi()
            | assigned(expand(SYMBOL_RANGES) | expand(IPA_RANGES))
            ) - EMOJI_EXCLUDE


def load_sc_face(ttc_path, bold):
    want = "Noto Sans CJK SC Bold" if bold else "Noto Sans CJK SC"
    for face in TTCollection(ttc_path).fonts:
        if face["name"].getDebugName(4) == want:
            return face
    raise SystemExit(f"{ttc_path} 里找不到 {want} 面")


def make_subset(font, unicodes, out_path):
    opts = subset.Options(flavor="woff2", hinting=False,
                          layout_features="*", name_IDs="*")
    ss = subset.Subsetter(options=opts)
    ss.populate(unicodes=sorted(unicodes))
    ss.subset(font)
    font.flavor = "woff2"
    font.save(out_path)
    return set(font.getBestCmap().keys())


def env(name, default):
    return os.environ.get(name, default)


JOBS = [
    ("NotoSansSC-Regular.woff2",
     lambda: load_sc_face(env("NOTO_CJK_TTC",
                              "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc"), False),
     lambda t: t),
    ("NotoSansSC-Bold.woff2",
     lambda: load_sc_face(env("NOTO_CJK_BOLD_TTC",
                              "/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc"), True),
     lambda t: t),
    ("NotoSansIPA-Regular.woff2",
     lambda: TTFont(env("NOTO_SANS", "/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf")),
     lambda t: expand(IPA_RANGES) | expand(SYMBOL_RANGES)),
    ("NotoSansIPA-Bold.woff2",
     lambda: TTFont(env("NOTO_SANS_BOLD", "/usr/share/fonts/truetype/noto/NotoSans-Bold.ttf")),
     lambda t: expand(IPA_RANGES) | expand(SYMBOL_RANGES)),
    ("LinverseSymbols-Regular.woff2",
     lambda: TTFont(env("DEJAVU_SANS", "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf")),
     lambda t: expand(SYMBOL_RANGES)),
    ("LinverseSymbols-Bold.woff2",
     lambda: TTFont(env("DEJAVU_SANS_BOLD", "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf")),
     lambda t: expand(SYMBOL_RANGES)),
]


def main():
    verify_only = "--verify-only" in sys.argv
    target = target_charset()
    print(f"目标字符集: {len(target)} 字"
          f"（lib 文案 {len(lib_chars())} / GB2312 汉字 {len(gb2312_hanzi())}"
          f" / IPA {len(expand(IPA_RANGES))} / 符号区间 {len(expand(SYMBOL_RANGES))}，"
          f"emoji {len(EMOJI_EXCLUDE)} 个除外走系统回退）")
    union = set()
    for out_name, loader, charset_of in JOBS:
        out_path = os.path.join(HERE, out_name)
        if verify_only:
            cmap = set(TTFont(out_path).getBestCmap().keys())
        else:
            font = loader()
            want = charset_of(target) & set(font.getBestCmap().keys())
            cmap = make_subset(font, want, out_path)
        union |= cmap
        print(f"{out_name}: cmap {len(cmap)} 字, {os.path.getsize(out_path)} 字节")
    missing = sorted(target - union)
    # 硬目标（lib 文案+GB2312+IPA）缺一不可；符号区间里三套源字体都没有
    # 字形的冷僻符号单列报告，不算缺字（界面/动态文本实际用到的都在 lib 里）。
    hard = (lib_chars() | gb2312_hanzi() | assigned(expand(IPA_RANGES))) - EMOJI_EXCLUDE
    hard_missing = sorted(hard - union)
    symbol_missing = [c for c in missing if c not in hard]
    print(f"缺字数（硬目标 lib+GB2312+IPA）: {len(hard_missing)}")
    if hard_missing:
        print("缺:", "".join(chr(c) for c in hard_missing))
        print(" ".join(f"U+{c:04X}" for c in hard_missing))
        return 1
    print(f"符号区间无源字形（冷僻符号，不计缺字）: {len(symbol_missing)} 个"
          + (": " + "".join(chr(c) for c in symbol_missing) if symbol_missing else ""))
    sc = set(TTFont(os.path.join(HERE, "NotoSansSC-Regular.woff2")).getBestCmap())
    ipa = set(TTFont(os.path.join(HERE, "NotoSansIPA-Regular.woff2")).getBestCmap())
    hanzi = {c for c in target if c >= 0x3400}
    print(f"SC 独立覆盖汉字: {len(hanzi & sc)}/{len(hanzi)}，缺 {len(hanzi - sc)}")
    print(f"IPA 套独立覆盖 IPA 全集: {len(expand(IPA_RANGES) & ipa)}/{len(expand(IPA_RANGES))}，"
          f"缺 {len(expand(IPA_RANGES) - ipa)}")
    return 0 if not (hanzi - sc) and not (expand(IPA_RANGES) - ipa) else 1


if __name__ == "__main__":
    sys.exit(main())
