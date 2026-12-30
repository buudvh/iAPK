#!/usr/bin/env python3
"""Subset NotoSansCJKsc-Regular.otf to the Han/kana/Hangul set the guest
needs (image had no CJK font: tofu). Run once when refreshing the font;
the subset is committed at Assets/fonts/NotoSansCJK-Regular.otf and
copied into the system image by Scripts/build_system_image.sh.
Source: notofonts/noto-cjk Sans/OTF/SimplifiedChinese (SIL OFL 1.1).
"""
import sys
from fontTools import subset

def charset():
    cps = set()
    cps.update(range(0x4E00, 0xA000))          # CJK Unified Ideographs
    cps.update(range(0x3000, 0x3040))          # CJK symbols/punctuation
    cps.update(range(0x3040, 0x3100))          # Hiragana + Katakana
    cps.update(range(0xFF00, 0xFFF0))          # Fullwidth forms
    # KS X 1001 Hangul syllables (the common 2,350)
    for b in range(0xB0, 0xC9):
        for lo in range(0xA1, 0xFF):
            try:
                ch = bytes([b, lo]).decode("euc_kr")
            except UnicodeDecodeError:
                continue
            if len(ch) == 1 and 0xAC00 <= ord(ch) <= 0xD7A3:
                cps.add(ord(ch))
    return sorted(cps)

def main(src, dst):
    font = subset.load_font(src, subset.Options(
        layout_features=["kern", "vert", "vrt2"],
        name_IDs="*", notdef_outline=True, recommended_glyphs=True))
    ss = subset.Subsetter(options=font._subset_options if hasattr(font, "_subset_options") else subset.Options(
        layout_features=["kern", "vert", "vrt2"], name_IDs="*",
        notdef_outline=True, recommended_glyphs=True))
    ss.populate(unicodes=charset())
    ss.subset(font)
    font.save(dst)
    cmap = font.getBestCmap()
    han = sum(1 for c in cmap if 0x4E00 <= c < 0xA000)
    kana = sum(1 for c in cmap if 0x3040 <= c < 0x3100)
    hangul = sum(1 for c in cmap if 0xAC00 <= c <= 0xD7A3)
    print(f"han={han} kana={kana} hangul={hangul}")

if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
