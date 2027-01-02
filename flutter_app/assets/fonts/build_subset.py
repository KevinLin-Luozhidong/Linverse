#!/usr/bin/env python3
"""重建 Linverse 内置字体子集（离线构建，不依赖 CDN）。

为什么内置：Flutter Web CanvasKit 无系统字体回退时，缺字会画黄色下划线/tofu；
大陆网络也不能依赖谷歌字体 CDN，所以把界面需要的字裁进 assets。

每套都有 Regular/Bold，只有第 1 套进 FontManifest，后三套首帧后由 FontLoader 注册：
  1. NotoSansSC      NotoSansSC-UI-*：lib 文案 + ASCII + 常用标点。思源缺的界面
                     符号按原回退顺序从下方两套同字重源字体取轮廓，首屏不依赖回退。
  2. NotoSansSCFull  NotoSansSC-{Regular,Bold}：源 Noto Sans CJK SC（系统 TTC 的 SC 面）
                     覆盖 lib 汉字 + GB2312 一级+二级全部 6763 汉字 + 龘䶮𠮷
                     （一级只够静态文案，用户昵称/教材/AI 回答等动态文本会撞二级字）
                     + 希腊/数学/箭头/CJK 标点/全角等常用符号
  3. NotoSansIPA     源 Noto Sans（CJK 字体没有 IPA 音标字形）
                     覆盖 IPA 扩展区+间隔修饰符+组合附加符号全集、ℂℕℚℝℤ 等
  4. LinverseSymbols 源 DejaVu Sans（补 ∁ ⌫ 等技术/数学符号）

源字体路径可用环境变量覆盖（默认本机系统字体）：
  NOTO_CJK_TTC / NOTO_CJK_BOLD_TTC / NOTO_SANS / NOTO_SANS_BOLD /
  DEJAVU_SANS / DEJAVU_SANS_BOLD
依赖：fonttools + brotli（pip install fonttools brotli）。

用法：python3 assets/fonts/build_subset.py [--verify-only]
验证：逐字重读回文件，检查 UI 独立覆盖、四套并集硬目标、字重和首屏体积。
      彩色 emoji 保持系统回退；区间中未使用且无源字形的符号单列，不计缺字。
许可：Noto 系列 SIL OFL 1.1；DejaVu 为宽松许可（可自由再分发/子集化）。
"""
import glob
import os
import unicodedata
import re
import sys

from fontTools import subset
from fontTools.misc.roundTools import otRound
from fontTools.pens.t2CharStringPen import T2CharStringPen
from fontTools.pens.transformPen import TransformPen
from fontTools.ttLib import TTCollection, TTFont

HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.path.dirname(os.path.dirname(HERE))
WEIGHTS = {"Regular": 400, "Bold": 700}
FAMILIES = ("NotoSansSC-UI", "NotoSansSC", "NotoSansIPA", "LinverseSymbols")
UI_LIMIT = 650_000
PUNCTUATION = set(map(ord, "，。！？、：；（）《》「」【】〈〉…—“”‘’·￥～％＃＠"))
EXTRA_HANZI = set(map(ord, "龘䶮𠮷"))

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


def path_for(family, weight):
    return os.path.join(HERE, f"{family}-{weight}.woff2")


def load_sc_face(ttc_path, bold):
    want = "Noto Sans CJK SC Bold" if bold else "Noto Sans CJK SC"
    for face in TTCollection(ttc_path).fonts:
        if face["name"].getDebugName(4) == want:
            return face
    raise SystemExit(f"{ttc_path} 里找不到 {want} 面")


def add_ui_symbols(font, missing, donors):
    """将缺失的 TrueType 符号按 em 等比转为思源 CID CFF 字形，不修改已有字形。"""
    top = font["CFF "].cff[0]
    strings = top.CharStrings
    free_names = (f"cid{cid:05d}" for cid in range(1, top.CIDCount)
                  if f"cid{cid:05d}" not in strings.charStrings)
    _, selector = strings.getItemAndSelector(font.getBestCmap()[ord("0")])
    private = top.FDArray[selector].Private
    origin = font["VORG"].defaultVertOriginY
    for donor in donors:
        cmap = donor.getBestCmap()
        glyphs = donor.getGlyphSet()
        scale = font["head"].unitsPerEm / donor["head"].unitsPerEm
        for code in sorted(missing & cmap.keys()):
            source = cmap[code]
            width, bearing = donor["hmtx"][source]
            advance = otRound(width * scale)
            pen = T2CharStringPen(advance - private.nominalWidthX, glyphs)
            glyphs[source].draw(TransformPen(pen, (scale, 0, 0, scale, 0, 0)))
            name = next(free_names)
            strings.charStrings[name] = len(top.charset)
            strings.charStringsIndex.append(pen.getCharString(private, strings.globalSubrs))
            top.charset.append(name)
            top.FDSelect.append(selector)
            font["hmtx"][name] = (advance, otRound(bearing * scale))
            top_bearing = origin - otRound(donor["glyf"][source].yMax * scale)
            font["vmtx"][name] = (font["head"].unitsPerEm, top_bearing)
            for table in font["cmap"].tables:
                if table.isUnicode() and table.format in (4, 12):
                    table.cmap[code] = name
            missing.remove(code)
    font.setGlyphOrder(top.charset)
    font["maxp"].numGlyphs = len(top.charset)


def make_subset(font, unicodes, out_path, donors=()):
    """UI 用默认排版特性（含 kern/locl/liga），后台字体保留全部替代字形。"""
    opts = subset.Options(flavor="woff2", hinting=False, name_IDs="*")
    if not donors:
        opts.layout_features = ["*"]
    ss = subset.Subsetter(options=opts)
    ss.populate(unicodes=sorted(unicodes))
    ss.subset(font)
    if donors:
        add_ui_symbols(font, unicodes - font.getBestCmap().keys(), donors)
    font.flavor = "woff2"
    font.recalcTimestamp = False
    font.save(out_path)


def build_weight(weight, ui, target):
    bold = weight == "Bold"
    suffix = "_BOLD" if bold else ""
    ttc = os.getenv(f"NOTO_CJK{suffix}_TTC",
                    f"/usr/share/fonts/opentype/noto/NotoSansCJK-{weight}.ttc")
    ipa = TTFont(os.getenv(f"NOTO_SANS{suffix}",
                           f"/usr/share/fonts/truetype/noto/NotoSans-{weight}.ttf"))
    dejavu = "DejaVuSans-Bold.ttf" if bold else "DejaVuSans.ttf"
    symbols = TTFont(os.getenv(f"DEJAVU_SANS{suffix}",
                               f"/usr/share/fonts/truetype/dejavu/{dejavu}"))
    make_subset(load_sc_face(ttc, bold), ui, path_for("NotoSansSC-UI", weight), (ipa, symbols))
    make_subset(load_sc_face(ttc, bold), target, path_for("NotoSansSC", weight))
    make_subset(ipa, expand(IPA_RANGES) | expand(SYMBOL_RANGES), path_for("NotoSansIPA", weight))
    make_subset(symbols, expand(SYMBOL_RANGES), path_for("LinverseSymbols", weight))


def check_missing(label, missing):
    print(f"{label}: {len(missing)}")
    if missing:
        print("缺:", " ".join(f"{chr(code)} U+{code:04X}" for code in sorted(missing)))
    return not missing


def main():
    verify_only = "--verify-only" in sys.argv
    text = lib_chars() - EMOJI_EXCLUDE
    ui = text | set(range(0x20, 0x7F)) | PUNCTUATION
    hanzi = gb2312_hanzi() | EXTRA_HANZI | {code for code in text if 0x3400 <= code <= 0x9FFF}
    ipa = assigned(expand(IPA_RANGES))
    hard = ui | hanzi | ipa
    target = hard | assigned(expand(SYMBOL_RANGES))
    print(f"lib 文案 {len(text)}（彩色 emoji 除外），UI {len(ui)}，"
          f"GB2312 汉字 {len(gb2312_hanzi())}，IPA {len(ipa)}")
    ok = True
    ui_bytes = 0
    for weight, expected in WEIGHTS.items():
        if not verify_only:
            build_weight(weight, ui, target)
        maps = {}
        for family in FAMILIES:
            path = path_for(family, weight)
            with TTFont(path) as font:
                maps[family] = set(font.getBestCmap())
                actual = font["OS/2"].usWeightClass
            size = os.path.getsize(path)
            print(f"{os.path.basename(path)}: cmap {len(maps[family])} 字, weight {actual}, {size} 字节")
            if actual != expected:
                print(f"字重错误，预期 {expected}")
                ok = False
            if family == "NotoSansSC-UI":
                ui_bytes += size
        union = set.union(*maps.values())
        ok &= check_missing("缺字数（UI 独立覆盖 lib+ASCII+标点）", ui - maps["NotoSansSC-UI"])
        ok &= check_missing("缺字数（硬目标 lib+GB2312+IPA）", hard - union)
        ok &= check_missing("完整版汉字缺字数", hanzi - maps["NotoSansSC"])
        ok &= check_missing("IPA 独立缺字数", ipa - maps["NotoSansIPA"])
        print(f"符号区间无源字形（冷僻符号，不计缺字）: {len(target - union)} 个")
    print(f"UI 两字重合计 {ui_bytes} 字节（上限 {UI_LIMIT}）")
    return 0 if ok and ui_bytes <= UI_LIMIT else 1


if __name__ == "__main__":
    sys.exit(main())
