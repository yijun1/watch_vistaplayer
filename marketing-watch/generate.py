#!/usr/bin/env python3
"""生成 VistaPlayer Apple Watch 版 App Store 营销截图。

6 张营销图 × 50 语言，尺寸 422 × 514（Apple Watch 截图规格）。
文案来自 data/<locale>.json，输出到 store/<locale>/screenshots/。
"""
import json
import os
import sys

from PIL import Image, ImageDraw, ImageFilter, ImageFont

from locales import LOCALE_FOLDERS

W, H = 422, 514
BASE = os.path.dirname(os.path.abspath(__file__))
DATA_DIR = os.path.join(BASE, "data")
STORE_DIR = os.path.join(BASE, "store")

# ---------------------------------------------------------------- 字体
# 每个文字体系一组字体；bold/reg 用名字在 ttc 里匹配，找不到回退 Arial Unicode。
FONT_DIR = "/System/Library/Fonts"
SUP = os.path.join(FONT_DIR, "Supplemental")
UNICODE_FONT = os.path.join(SUP, "Arial Unicode.ttf")

SCRIPT_FONTS = {
    "latin":      (os.path.join(FONT_DIR, "Avenir Next.ttc"), ["Bold"], ["Regular", "Book"]),
    "greek":      (os.path.join(FONT_DIR, "Helvetica.ttc"), ["Bold"], ["Regular"]),
    "cyrillic":   (os.path.join(FONT_DIR, "Helvetica.ttc"), ["Bold"], ["Regular"]),
    "zh-Hans":    (os.path.join(FONT_DIR, "Hiragino Sans GB.ttc"), ["W6"], ["W3"]),
    "zh-Hant":    (UNICODE_FONT, [], []),
    "ja":         (os.path.join(FONT_DIR, "ヒラギノ角ゴシック W6.ttc"), [], []),
    "ja_reg":     (os.path.join(FONT_DIR, "ヒラギノ角ゴシック W3.ttc"), [], []),
    "ko":         (os.path.join(FONT_DIR, "AppleSDGothicNeo.ttc"), ["Bold"], ["Regular"]),
    # GeezaPro/ArialHB 在此系统上不覆盖拉丁字形，阿拉伯/希伯来统一用 Arial Unicode（无粗体，渲染时加描边仿粗体）
    "arabic":     (UNICODE_FONT, [], []),
    "hebrew":     (UNICODE_FONT, [], []),
    "devanagari": (os.path.join(FONT_DIR, "Kohinoor.ttc"), ["Bold", "Semibold"], ["Regular"]),
    "bangla":     (os.path.join(FONT_DIR, "KohinoorBangla.ttc"), ["Bold", "Semibold"], ["Regular"]),
    "gujarati":   (os.path.join(FONT_DIR, "KohinoorGujarati.ttc"), ["Bold", "Semibold"], ["Regular"]),
    "gurmukhi":   (os.path.join(SUP, "Gurmukhi MN.ttc"), ["Bold"], ["Regular"]),
    "kannada":    (os.path.join(SUP, "Kannada MN.ttc"), ["Bold"], ["Regular"]),
    "malayalam":  (os.path.join(SUP, "Malayalam MN.ttc"), ["Bold"], ["Regular"]),
    "oriya":      (os.path.join(SUP, "Oriya MN.ttc"), ["Bold"], ["Regular"]),
    "tamil":      (os.path.join(SUP, "Tamil MN.ttc"), ["Bold"], ["Regular"]),
    "telugu":     (os.path.join(FONT_DIR, "KohinoorTelugu.ttc"), ["Bold", "Semibold"], ["Regular"]),
    "thai":       (os.path.join(FONT_DIR, "Thonburi.ttc"), ["Bold"], ["Regular"]),
}

LOCALE_SCRIPT = {}
for _l in ("en-US", "en-AU", "en-CA", "en-GB", "ca", "hr", "cs", "da", "nl-NL",
           "fi", "fr-FR", "fr-CA", "de-DE", "hu", "id", "it", "ms", "no", "pl",
           "pt-BR", "pt-PT", "ro", "sk", "sl-SI", "es-MX", "es-ES", "sv", "tr", "vi"):
    LOCALE_SCRIPT[_l] = "latin"
LOCALE_SCRIPT.update({
    "el": "greek", "ru": "cyrillic", "uk": "cyrillic",
    "zh-Hans": "zh-Hans", "zh-Hant": "zh-Hant", "ja": "ja", "ko": "ko",
    "ar-SA": "arabic", "ur-PK": "arabic", "he": "hebrew",
    "hi": "devanagari", "mr-IN": "devanagari", "bn-BD": "bangla",
    "gu-IN": "gujarati", "pa-IN": "gurmukhi", "kn-IN": "kannada",
    "ml-IN": "malayalam", "or-IN": "oriya", "ta-IN": "tamil",
    "te-IN": "telugu", "th": "thai",
})

RTL_LOCALES = {"ar-SA", "he", "ur-PK"}

# 字体无粗体字重的文字体系：渲染标题/kicker 时加同色描边仿粗体
FAKE_BOLD_SCRIPTS = {"arabic", "hebrew", "zh-Hant"}

_font_cache = {}


def _scan_ttc(path, hints, size):
    """在 ttc 中按名字找字重；单文件字体直接 index=0。"""
    if not path.endswith(".ttc"):
        return ImageFont.truetype(path, size)
    for i in range(20):
        try:
            f = ImageFont.truetype(path, size, index=i)
        except Exception:
            break
        name = " ".join(f.getname())
        if any(h in name for h in hints):
            return f
    return None


def font(locale, weight, size):
    key = (locale, weight, size)
    if key in _font_cache:
        return _font_cache[key]
    script = LOCALE_SCRIPT.get(locale, "latin")
    if script == "ja" and weight != "bold":
        path, bh, rh = SCRIPT_FONTS["ja_reg"]
        f = ImageFont.truetype(path, size)
    else:
        path, bold_hints, reg_hints = SCRIPT_FONTS[script]
        hints = bold_hints if weight == "bold" else reg_hints
        f = None
        if hints and os.path.exists(path):
            f = _scan_ttc(path, hints, size)
        if f is None:
            f = ImageFont.truetype(path, size) if os.path.exists(path) else None
    if f is None:
        f = ImageFont.truetype(UNICODE_FONT, size)
    _font_cache[key] = f
    return f


# ---------------------------------------------------------------- 基础绘图
def lerp(a, b, t):
    return a + (b - a) * t


def lerp_rgb(c1, c2, t):
    return tuple(int(lerp(a, b, t)) for a, b in zip(c1, c2))


def vgradient(w, h, top, bottom):
    img = Image.new("RGB", (w, h))
    px = img.load()
    for y in range(h):
        c = lerp_rgb(top, bottom, y / max(h - 1, 1))
        for x in range(w):
            px[x, y] = c
    return img


def glow(base, center, radius, color, alpha):
    layer = Image.new("L", base.size, 0)
    d = ImageDraw.Draw(layer)
    x, y = center
    d.ellipse([x - radius, y - radius, x + radius, y + radius], fill=alpha)
    layer = layer.filter(ImageFilter.GaussianBlur(radius * 0.55))
    base.paste(Image.new("RGB", base.size, color), (0, 0), layer)


def draw_text(d, xy, s, f, fill, locale, anchor="mm", bold_stroke=False):
    kw = {"font": f, "fill": fill, "anchor": anchor}
    if locale in RTL_LOCALES:
        kw["direction"] = "rtl"
    if bold_stroke:
        kw["stroke_width"] = max(1, f.size // 28)
        kw["stroke_fill"] = fill
    d.text(xy, s, **kw)


def fit_font(d, locale, weight, text, start_size, max_w, min_size=16):
    size = start_size
    while size > min_size:
        f = font(locale, weight, size)
        kw = {"font": f}
        if locale in RTL_LOCALES:
            kw["direction"] = "rtl"
        if d.textlength(text, **kw) <= max_w:
            return f
        size -= 1
    return font(locale, weight, min_size)


def text_len(d, s, f, locale):
    kw = {"font": f}
    if locale in RTL_LOCALES:
        kw["direction"] = "rtl"
    return d.textlength(s, **kw)


# ---------------------------------------------------------------- 幻灯片定义
SLIDES = [
    {"accent": (255, 138, 0), "accent2": (255, 82, 82), "variant": "hero"},
    {"accent": (52, 211, 153), "accent2": (56, 189, 248), "variant": "transfer"},
    {"accent": (255, 159, 67), "accent2": (255, 205, 110), "variant": "formats"},
    {"accent": (96, 165, 250), "accent2": (167, 139, 250), "variant": "lyrics"},
    {"accent": (244, 114, 182), "accent2": (251, 146, 60), "variant": "queue"},
    {"accent": (34, 211, 238), "accent2": (129, 140, 248), "variant": "offline"},
]


# ---------------------------------------------------------------- 手表界面 mockup（内部文字保持语言中立）
def icon_play(d, cx, cy, r, color):
    d.polygon([(cx - r * 0.45, cy - r * 0.62), (cx - r * 0.45, cy + r * 0.62),
               (cx + r * 0.72, cy)], fill=color)


def icon_next(d, cx, cy, r, color):
    d.polygon([(cx - r * 0.62, cy - r * 0.6), (cx - r * 0.62, cy + r * 0.6),
               (cx + r * 0.32, cy)], fill=color)
    d.rectangle([cx + r * 0.44, cy - r * 0.62, cx + r * 0.66, cy + r * 0.62], fill=color)


def icon_prev(d, cx, cy, r, color):
    d.polygon([(cx + r * 0.62, cy - r * 0.6), (cx + r * 0.62, cy + r * 0.6),
               (cx - r * 0.32, cy)], fill=color)
    d.rectangle([cx - r * 0.66, cy - r * 0.62, cx - r * 0.44, cy + r * 0.62], fill=color)


def bar(d, cx, cy, w, h, color):
    d.rounded_rectangle([cx - w / 2, cy - h / 2, cx + w / 2, cy + h / 2],
                        radius=h / 2, fill=color)


def screen_base(w, h, accent):
    img = vgradient(w, h, (18, 20, 30), (8, 9, 16))
    glow(img, (int(w * 0.75), int(h * 0.2)), int(w * 0.5), accent, 46)
    return img


def mockup_screen(variant, accent, w, h):
    """渲染手表屏幕内容（不含边框）。文字保持最少且语言中立。"""
    img = screen_base(w, h, accent)
    d = ImageDraw.Draw(img, "RGBA")
    u = w / 100.0

    if variant == "hero":
        # 正在播放：唱片 + 进度弧 + 控制行
        cx, cy, r = w / 2, h * 0.36, u * 22
        d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=(24, 26, 38, 255))
        d.ellipse([cx - r, cy - r, cx + r, cy + r], outline=(255, 255, 255, 40),
                  width=max(1, int(u * 0.5)))
        for rr, a in ((0.82, 26), (0.62, 20)):
            d.ellipse([cx - r * rr, cy - r * rr, cx + r * rr, cy + r * rr],
                      outline=(255, 255, 255, a), width=max(1, int(u * 0.4)))
        d.ellipse([cx - r * 0.3, cy - r * 0.3, cx + r * 0.3, cy + r * 0.3], fill=accent)
        d.ellipse([cx - r * 0.08, cy - r * 0.08, cx + r * 0.08, cy + r * 0.08],
                  fill=(10, 11, 18, 255))
        # 进度条
        py = h * 0.68
        bar(d, w / 2, py, w * 0.8, u * 1.6, (255, 255, 255, 46))
        bar(d, w * 0.1 + (w * 0.8) * 0.21, py, w * 0.8 * 0.42, u * 1.6, accent)
        d.ellipse([w * 0.1 + w * 0.8 * 0.42 - u * 2, py - u * 2,
                   w * 0.1 + w * 0.8 * 0.42 + u * 2, py + u * 2], fill=(255, 255, 255, 255))
        # 控制行
        ry = h * 0.82
        icon_prev(d, w * 0.26, ry, u * 6, (230, 234, 242, 255))
        d.ellipse([w * 0.5 - u * 9, ry - u * 9, w * 0.5 + u * 9, ry + u * 9], fill=accent)
        icon_play(d, w * 0.5 + u * 0.8, ry, u * 5.4, (16, 17, 26, 255))
        icon_next(d, w * 0.74, ry, u * 6, (230, 234, 242, 255))

    elif variant == "transfer":
        # Mac → 手表 下载列表
        rows = [("Interstellar.mp4", 1.0, accent), ("Starlight.flac", 0.62, accent),
                ("Ocean.mp3", 0.18, accent)]
        y = h * 0.2
        rh = h * 0.2
        for name, prog, col in rows:
            d.rounded_rectangle([w * 0.07, y, w * 0.93, y + rh * 0.82],
                                radius=u * 3, fill=(255, 255, 255, 16))
            d.rounded_rectangle([w * 0.11, y + rh * 0.18, w * 0.11 + u * 9,
                                 y + rh * 0.18 + u * 9], radius=u * 2, fill=col)
            f = ImageFont.truetype(os.path.join(FONT_DIR, "Avenir Next.ttc"), int(u * 4.2))
            d.text((w * 0.26, y + rh * 0.26), name, font=f,
                   fill=(228, 232, 240, 255), anchor="lm")
            bar(d, (w * 0.26 + w * 0.89) / 2, y + rh * 0.62, w * 0.63, u * 1.4,
                (255, 255, 255, 40))
            bar(d, w * 0.26 + (w * 0.63 * prog) / 2, y + rh * 0.62,
                w * 0.63 * prog, u * 1.4, col)
            y += rh
        # wifi 弧线
        for i, rr in enumerate((u * 7, u * 4.8, u * 2.6)):
            d.arc([w / 2 - rr, h * 0.9 - rr * 0.7, w / 2 + rr, h * 0.9 + rr * 1.3],
                  start=200, end=340, fill=(120, 200, 255, 220), width=max(2, int(u * 0.9)))

    elif variant == "formats":
        # 格式徽标网格（拉丁缩写，语言中立）
        badges = ["MP3", "M4A", "FLAC", "OGG", "WAV", "MP4", "MOV", "AAC", "OPUS"]
        f = ImageFont.truetype(os.path.join(FONT_DIR, "Avenir Next.ttc"), int(u * 5.2))
        cols = 3
        bw, bh, gap = u * 26, u * 12, u * 3
        gx = (w - cols * bw - (cols - 1) * gap) / 2
        gy = h * 0.16
        for i, name in enumerate(badges):
            x = gx + (i % cols) * (bw + gap)
            yy = gy + (i // cols) * (bh + gap)
            hl = i in (0, 2, 5)
            d.rounded_rectangle([x, yy, x + bw, yy + bh], radius=bh * 0.32,
                                fill=accent if hl else (255, 255, 255, 22),
                                outline=None if hl else (255, 255, 255, 55),
                                width=max(1, int(u * 0.4)))
            d.text((x + bw / 2, yy + bh / 2), name, font=f,
                   fill=(16, 17, 26, 255) if hl else (232, 236, 244, 255), anchor="mm")

    elif variant == "lyrics":
        # 全屏滚动歌词（横条代替文字，中间行高亮）
        widths = [0.46, 0.6, 0.72, 0.55, 0.4]
        y = h * 0.2
        for i, wp in enumerate(widths):
            cur = i == 2
            bar(d, w / 2, y, w * wp, u * (3.2 if cur else 2.4),
                accent if cur else (255, 255, 255, 44 + 30 * (2 - abs(i - 2)) // 2))
            y += h * 0.155
        # 顶部唱片小圆
        r = u * 5
        d.ellipse([w / 2 - r, h * 0.06 - r, w / 2 + r, h * 0.06 + r],
                  outline=(255, 255, 255, 70), width=max(1, int(u * 0.5)))
        d.ellipse([w / 2 - u * 1.4, h * 0.06 - u * 1.4, w / 2 + u * 1.4, h * 0.06 + u * 1.4],
                  fill=accent)

    elif variant == "queue":
        # 播放队列列表
        y = h * 0.14
        rh = h * 0.17
        for i in range(4):
            cur = i == 0
            d.rounded_rectangle([w * 0.07, y, w * 0.93, y + rh * 0.8],
                                radius=u * 3,
                                fill=(255, 255, 255, 26) if cur else (255, 255, 255, 12))
            d.rounded_rectangle([w * 0.11, y + rh * 0.16, w * 0.11 + u * 10,
                                 y + rh * 0.16 + u * 10], radius=u * 2,
                                fill=accent if cur else (120, 128, 146, 255))
            tx = w * 0.27
            bar(d, tx + w * 0.24, y + rh * 0.3, w * 0.48, u * 2.0,
                (235, 238, 245, 230) if cur else (200, 205, 216, 160))
            bar(d, tx + w * 0.17, y + rh * 0.6, w * 0.34, u * 1.6,
                (150, 156, 170, 140))
            y += rh
        # 底部连播箭头
        icon_next(d, w / 2, h * 0.88, u * 5, accent)

    elif variant == "offline":
        # 离线播放：大播放键 + 波形
        cx, cy, r = w / 2, h * 0.4, u * 16
        d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=accent)
        icon_play(d, cx + u * 1.4, cy, u * 8.5, (16, 17, 26, 255))
        import random
        rnd = random.Random(11)
        n = 17
        bw_total = w * 0.8
        step = bw_total / n
        for i in range(n):
            amp = (0.3 + 0.7 * abs(rnd.uniform(-1, 1))) * u * 12
            x = w * 0.1 + i * step + step / 2
            col = accent if i < n * 0.45 else (255, 255, 255, 70)
            d.rounded_rectangle([x - u * 1.1, h * 0.72 - amp / 2, x + u * 1.1,
                                 h * 0.72 + amp / 2], radius=u * 1.1, fill=col)
        bar(d, w / 2, h * 0.88, w * 0.5, u * 1.6, (255, 255, 255, 40))
        bar(d, w * 0.25 + w * 0.5 * 0.225, h * 0.88, w * 0.5 * 0.45, u * 1.6, accent)

    return img


def watch_mockup(variant, accent, mw, mh):
    """表壳 + 屏幕，返回 RGBA。"""
    img = Image.new("RGBA", (mw, mh), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    rad = int(mw * 0.24)
    d.rounded_rectangle([0, 0, mw - 1, mh - 1], radius=rad, fill=(13, 14, 21, 255))
    d.rounded_rectangle([0, 0, mw - 1, mh - 1], radius=rad,
                        outline=(72, 76, 92, 255), width=max(1, mw // 300))
    # 数码表冠与侧边按钮
    d.rounded_rectangle([mw - 2, int(mh * 0.18), mw + 2, int(mh * 0.30)],
                        radius=2, fill=(60, 64, 78, 255))
    d.rounded_rectangle([mw - 2, int(mh * 0.33), mw + 1, int(mh * 0.42)],
                        radius=1, fill=(60, 64, 78, 255))
    sw = max(3, int(mw * 0.045))
    screen = mockup_screen(variant, accent, mw - sw * 2, mh - sw * 2)
    mask = Image.new("L", screen.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle(
        [0, 0, screen.size[0] - 1, screen.size[1] - 1], radius=rad - sw, fill=255)
    img.paste(screen, (sw, sw), mask)
    return img


def with_shadow(mock, blur, alpha=150, offset=(0, 0)):
    w, h = mock.size
    pad = blur * 2
    out = Image.new("RGBA", (w + pad * 2, h + pad * 2), (0, 0, 0, 0))
    sh = Image.new("L", out.size, 0)
    sh.paste(mock.split()[3], (pad + offset[0], pad + offset[1]))
    sh = sh.filter(ImageFilter.GaussianBlur(blur))
    black = Image.new("RGBA", out.size, (0, 0, 0, 255))
    black.putalpha(sh.point(lambda v: v * alpha // 255))
    out = Image.alpha_composite(out, black)
    out.alpha_composite(mock, (pad, pad))
    return out, pad


# ---------------------------------------------------------------- 版式
def compose(locale, slide_text, idx):
    slide = SLIDES[idx]
    accent, accent2 = slide["accent"], slide["accent2"]

    bg = vgradient(W, H, (13, 15, 26), (7, 8, 16))
    glow(bg, (int(W * 0.85), int(H * 0.16)), int(W * 0.55), accent, 58)
    glow(bg, (int(W * 0.1), int(H * 0.9)), int(W * 0.5), accent2, 40)
    d = ImageDraw.Draw(bg, "RGBA")

    # kicker（"→" 在多款字体中缺字形，渲染时统一替换为 "»"；JSON 数据保持原文）
    fake_bold = LOCALE_SCRIPT.get(locale, "latin") in FAKE_BOLD_SCRIPTS
    f_k = font(locale, "bold", 15)
    draw_text(d, (W / 2, int(H * 0.075)), slide_text["kicker"].replace("→", "»"), f_k,
              lerp_rgb(accent, (255, 255, 255), 0.25), locale, bold_stroke=fake_bold)

    # 标题（自动缩小以适配宽度）
    y = int(H * 0.145)
    for line in slide_text["title"]:
        f_t = fit_font(d, locale, "bold", line, 33, W * 0.9)
        draw_text(d, (W / 2, y), line, f_t, (246, 248, 252), locale,
                  bold_stroke=fake_bold)
        y += 40

    # 手表 mockup
    mw = int(W * 0.58)
    mh = int(mw * 1.22)
    mock = watch_mockup(slide["variant"], accent, mw, mh)
    mock, pad = with_shadow(mock, 18, 150, (0, 5))
    bg_rgba = bg.convert("RGBA")
    bg_rgba.alpha_composite(mock, ((W - mw) // 2 - pad, H - int(H * 0.04) - mh - pad))
    return bg_rgba.convert("RGB")


def main():
    locales = sorted(f[:-5] for f in os.listdir(DATA_DIR) if f.endswith(".json"))
    only = sys.argv[1:] or None
    count = 0
    for locale in locales:
        if only and locale not in only:
            continue
        with open(os.path.join(DATA_DIR, locale + ".json"), encoding="utf-8") as fp:
            data = json.load(fp)
        od = os.path.join(STORE_DIR, LOCALE_FOLDERS[locale], "screenshots")
        os.makedirs(od, exist_ok=True)
        for i in range(6):
            img = compose(locale, data["screenshots"][i], i)
            p = os.path.join(od, f"{i+1:02d}_{SLIDES[i]['variant']}.png")
            img.save(p, "PNG")
            count += 1
        print("done", locale)
    print("total images:", count)


if __name__ == "__main__":
    main()
