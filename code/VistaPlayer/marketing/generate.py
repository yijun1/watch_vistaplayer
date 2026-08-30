#!/usr/bin/env python3
"""Generate VistaPlayer App Store marketing images.

6 slides x 2 languages (zh/en) x 3 devices (iphone 2778x1284,
ipad 2732x2048, watch 422x514) = 36 PNG files.
"""
import os
from PIL import Image, ImageDraw, ImageFont, ImageFilter

# ---------------------------------------------------------------- fonts
ZH_FONT = "/System/Library/Fonts/Hiragino Sans GB.ttc"
EN_FONT = "/System/Library/Fonts/Avenir Next.ttc"
ZH_BOLD, ZH_REG = 2, 0
EN_BOLD, EN_DEMI, EN_MED, EN_REG = 0, 2, 5, 7

_font_cache = {}

def font(lang, weight, size):
    key = (lang, weight, size)
    if key not in _font_cache:
        if lang == "zh":
            idx = ZH_BOLD if weight == "bold" else ZH_REG
            _font_cache[key] = ImageFont.truetype(ZH_FONT, size, index=idx)
        else:
            idx = {"bold": EN_BOLD, "demi": EN_DEMI,
                   "med": EN_MED, "reg": EN_REG}[weight]
            _font_cache[key] = ImageFont.truetype(EN_FONT, size, index=idx)
    return _font_cache[key]

# ---------------------------------------------------------------- helpers
def rgb(c):
    return tuple(c)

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
    """Add a soft radial glow onto base (RGB image)."""
    layer = Image.new("L", base.size, 0)
    d = ImageDraw.Draw(layer)
    x, y = center
    d.ellipse([x - radius, y - radius, x + radius, y + radius], fill=alpha)
    layer = layer.filter(ImageFilter.GaussianBlur(radius * 0.55))
    tint = Image.new("RGB", base.size, color)
    base.paste(tint, (0, 0), layer)

def rrect(draw, box, r, **kw):
    draw.rounded_rectangle(box, radius=r, **kw)

def text_size(draw, s, f):
    b = draw.textbbox((0, 0), s, font=f)
    return b[2] - b[0], b[3] - b[1]

def draw_text(draw, xy, s, f, fill, anchor="la", stroke_width=0, stroke_fill=None):
    draw.text(xy, s, font=f, fill=fill, anchor=anchor,
              stroke_width=stroke_width, stroke_fill=stroke_fill)

# ---------------------------------------------------------------- content
SLIDES = [
    {
        "accent": (139, 103, 255), "accent2": (0, 199, 255),
        "scene": ((36, 22, 68), (10, 10, 26), (255, 138, 92)),
        "zh": {
            "kicker": "VISTAPLAYER · 全格式视频播放器",
            "title": ["你的口袋影院"],
            "sub": "强大 mpv 内核，打开即播，丝滑流畅",
            "watch_kicker": "VISTAPLAYER",
            "watch_title": ["口袋影院"],
        },
        "en": {
            "kicker": "VISTAPLAYER · VIDEO PLAYER",
            "title": ["Your Pocket", "Cinema"],
            "sub": "Powered by mpv. Just press play.",
            "watch_kicker": "VISTAPLAYER",
            "watch_title": ["Pocket", "Cinema"],
        },
        "variant": "hero",
    },
    {
        "accent": (255, 159, 67), "accent2": (255, 82, 82),
        "scene": ((64, 28, 16), (16, 10, 20), (255, 205, 110)),
        "zh": {
            "kicker": "全格式 · 硬解码",
            "title": ["拖进来，就能播"],
            "sub": "MKV · MP4 · AVI · MOV · FLV · WMV，4K HDR 硬件加速",
            "watch_kicker": "全格式",
            "watch_title": ["打开即播"],
        },
        "en": {
            "kicker": "EVERY FORMAT · HARDWARE DECODING",
            "title": ["Drop It.", "Play It."],
            "sub": "MKV, MP4, AVI, MOV, FLV, WMV — silky 4K HDR",
            "watch_kicker": "ALL FORMATS",
            "watch_title": ["Just Play"],
        },
        "variant": "formats",
    },
    {
        "accent": (52, 211, 153), "accent2": (56, 189, 248),
        "scene": ((12, 48, 44), (8, 14, 24), (255, 214, 140)),
        "zh": {
            "kicker": "SMB · WEBDAV · HTTP",
            "title": ["局域网 秒变影院"],
            "sub": "直连 NAS 与电脑共享，WiFi 一键传片",
            "watch_kicker": "SMB · WEBDAV",
            "watch_title": ["网络串流"],
        },
        "en": {
            "kicker": "SMB · WEBDAV · HTTP",
            "title": ["Your Network,", "Your Cinema"],
            "sub": "Stream from NAS & shares, upload over WiFi",
            "watch_kicker": "SMB · WEBDAV",
            "watch_title": ["Stream", "It All"],
        },
        "variant": "network",
    },
    {
        "accent": (96, 165, 250), "accent2": (167, 139, 250),
        "scene": ((18, 30, 66), (10, 12, 28), (140, 190, 255)),
        "zh": {
            "kicker": "ASS 特效字幕 · 双字幕",
            "title": ["字幕 淋漓尽致"],
            "sub": "ASS/SSA 特效完美渲染，双语字幕同屏对照",
            "watch_kicker": "ASS · 双字幕",
            "watch_title": ["特效字幕"],
        },
        "en": {
            "kicker": "ASS SUBTITLES · DUAL SUBS",
            "title": ["Subtitles,", "Perfected"],
            "sub": "Pixel-perfect ASS/SSA rendering & dual subtitles",
            "watch_kicker": "ASS · DUAL SUBS",
            "watch_title": ["Perfect", "Subs"],
        },
        "variant": "subtitles",
    },
    {
        "accent": (244, 114, 182), "accent2": (251, 146, 60),
        "scene": ((58, 18, 46), (16, 10, 24), (255, 170, 120)),
        "zh": {
            "kicker": "手势 · 缩略图 · 断点续播",
            "title": ["操控 一气呵成"],
            "sub": "滑动调节亮度音量，拖动预览画面，看到哪记到哪",
            "watch_kicker": "手势 · 续播",
            "watch_title": ["一挥即达"],
        },
        "en": {
            "kicker": "GESTURES · PREVIEW · RESUME",
            "title": ["Control at", "Your Fingertips"],
            "sub": "Swipe for brightness & volume, thumbnail seek, auto-resume",
            "watch_kicker": "GESTURES",
            "watch_title": ["Swipe &", "Go"],
        },
        "variant": "gestures",
    },
    {
        "accent": (34, 211, 238), "accent2": (129, 140, 248),
        "scene": ((14, 40, 62), (8, 12, 26), (150, 230, 255)),
        "zh": {
            "kicker": "画中画 · 后台音频",
            "title": ["小窗播放 不中断"],
            "sub": "边聊边看，锁屏继续听，精彩不掉线",
            "watch_kicker": "画中画",
            "watch_title": ["小窗续播"],
        },
        "en": {
            "kicker": "PICTURE IN PICTURE · BACKGROUND AUDIO",
            "title": ["Never Miss", "a Moment"],
            "sub": "Floating window playback & background audio",
            "watch_kicker": "PICTURE IN PICTURE",
            "watch_title": ["Keep", "Watching"],
        },
        "variant": "pip",
    },
]

DEVICES = {
    "iphone": (2778, 1284),
    "ipad": (2732, 2048),
    "watch": (422, 514),
}

# ---------------------------------------------------------------- scene art
def video_scene(w, h, sky_top, sky_bottom, sun):
    """A cinematic landscape still, used as the 'video' in the player."""
    img = vgradient(w, h, sky_top, sky_bottom)
    glow(img, (int(w * 0.62), int(h * 0.34)), int(w * 0.22), sun, 150)
    d = ImageDraw.Draw(img)
    # sun disc
    sx, sy, sr = int(w * 0.62), int(h * 0.34), int(w * 0.045)
    d.ellipse([sx - sr, sy - sr, sx + sr, sy + sr], fill=lerp_rgb(sun, (255, 255, 255), 0.55))
    # mountain layers
    import random
    rnd = random.Random(7)
    for layer, (base_y, amp, shade) in enumerate([
        (0.62, 0.16, 0.25), (0.74, 0.13, 0.45), (0.88, 0.10, 0.7),
    ]):
        pts = [(0, h)]
        x = 0
        while x < w:
            peak_y = h * base_y - rnd.uniform(0.3, 1.0) * h * amp
            pts.append((x, peak_y))
            x += int(w * rnd.uniform(0.08, 0.2))
        pts += [(w, h * base_y - rnd.uniform(0.3, 1.0) * h * amp), (w, h)]
        col = lerp_rgb(sky_bottom, (0, 0, 0), shade)
        d.polygon(pts, fill=col)
    # film grain-ish vignette
    vig = Image.new("L", (w, h), 0)
    dv = ImageDraw.Draw(vig)
    dv.rectangle([0, 0, w, h], fill=60)
    dv.rounded_rectangle([int(w*0.04), int(h*0.04), int(w*0.96), int(h*0.96)],
                         radius=int(w*0.05), fill=0)
    vig = vig.filter(ImageFilter.GaussianBlur(w * 0.06))
    img.paste(Image.new("RGB", (w, h), (0, 0, 0)), (0, 0), vig)
    return img

# ---------------------------------------------------------------- icons
def icon_play(d, cx, cy, r, color):
    d.polygon([(cx - r * 0.45, cy - r * 0.62), (cx - r * 0.45, cy + r * 0.62),
               (cx + r * 0.72, cy)], fill=color)

def icon_pause(d, cx, cy, r, color):
    bw = r * 0.34
    d.rounded_rectangle([cx - r * 0.6, cy - r * 0.62, cx - r * 0.6 + bw, cy + r * 0.62],
                        radius=bw * 0.4, fill=color)
    d.rounded_rectangle([cx + r * 0.6 - bw, cy - r * 0.62, cx + r * 0.6, cy + r * 0.62],
                        radius=bw * 0.4, fill=color)

def icon_fullscreen(d, cx, cy, r, color, lw):
    for dx, dy in [(-1, -1), (1, -1), (-1, 1), (1, 1)]:
        x0, y0 = cx + dx * r, cy + dy * r
        d.line([(x0, y0 - dy * r * 0.55), (x0, y0)], fill=color, width=lw)
        d.line([(x0 - dx * r * 0.55, y0), (x0, y0)], fill=color, width=lw)

def icon_cc(d, cx, cy, r, color, lw):
    d.rounded_rectangle([cx - r, cy - r * 0.75, cx + r, cy + r * 0.75],
                        radius=r * 0.25, outline=color, width=lw)
    for ox in (-r * 0.42, r * 0.18):
        d.arc([cx + ox - r * 0.3, cy - r * 0.36, cx + ox + r * 0.34, cy + r * 0.36],
              start=70, end=290, fill=color, width=lw)

def icon_wifi(d, cx, cy, r, color, lw):
    for i, rr in enumerate((r, r * 0.66, r * 0.34)):
        d.arc([cx - rr, cy - rr * 0.7, cx + rr, cy + rr * 1.3],
              start=200, end=340, fill=color, width=lw)
    d.ellipse([cx - lw, cy + r * 0.55, cx + lw, cy + r * 0.55 + lw * 2], fill=color)

def icon_server(d, box, color):
    x0, y0, x1, y1 = box
    w = x1 - x0
    d.rounded_rectangle(box, radius=w * 0.18, fill=color)
    d.line([(x0 + w*0.16, (y0+y1)//2), (x1 - w*0.16, (y0+y1)//2)],
           fill=(10, 12, 24), width=max(2, int(w*0.07)))
    d.ellipse([x0 + w*0.62, (y0+y1)//2 - w*0.06, x0 + w*0.74, (y0+y1)//2 + w*0.06],
              fill=(120, 255, 170))

def icon_folder(d, box, color):
    x0, y0, x1, y1 = box
    w, h = x1 - x0, y1 - y0
    d.rounded_rectangle([x0, y0 + h*0.18, x1, y1], radius=w*0.12, fill=color)
    d.rounded_rectangle([x0, y0, x0 + w*0.45, y0 + h*0.34], radius=w*0.12, fill=color)

def icon_sun(d, cx, cy, r, color, lw):
    d.ellipse([cx - r*0.5, cy - r*0.5, cx + r*0.5, cy + r*0.5], outline=color, width=lw)
    import math
    for i in range(8):
        a = math.pi / 4 * i
        d.line([(cx + math.cos(a) * r * 0.72, cy + math.sin(a) * r * 0.72),
                (cx + math.cos(a) * r, cy + math.sin(a) * r)], fill=color, width=lw)

def icon_vol(d, cx, cy, r, color, lw):
    d.polygon([(cx - r, cy - r*0.35), (cx - r*0.35, cy - r*0.35),
               (cx + r*0.15, cy - r*0.8), (cx + r*0.15, cy + r*0.8),
               (cx - r*0.35, cy + r*0.35), (cx - r, cy + r*0.35)], fill=color)
    d.arc([cx - r*0.1, cy - r*0.55, cx + r*0.9, cy + r*0.55], 300, 60, fill=color, width=lw)

# ---------------------------------------------------------------- player mockup
def glass(draw_img, box, radius, alpha=110):
    """Translucent dark rounded panel."""
    x0, y0, x1, y1 = [int(v) for v in box]
    w, h = x1 - x0, y1 - y0
    panel = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    pd = ImageDraw.Draw(panel)
    pd.rounded_rectangle([0, 0, w - 1, h - 1], radius=radius, fill=(12, 14, 24, alpha))
    pd.rounded_rectangle([0, 0, w - 1, h - 1], radius=radius,
                         outline=(255, 255, 255, 36), width=max(1, w // 400))
    draw_img.paste(panel, (x0, y0), panel)

def draw_player_chrome(img, lang, accent, u, title="Interstellar.2014.2160p.BluRay.mkv"):
    """Shared player UI: top bar + bottom control bar. u = unit (w/100)."""
    d = ImageDraw.Draw(img, "RGBA")
    w, h = img.size
    # top bar
    glass(img, (u * 2.2, u * 2.2, w - u * 2.2, u * 8.2), u * 2.4, 90)
    f_title = font(lang, "med" if lang == "en" else "reg", int(u * 2.9))
    d.polygon([(u*5.4, u*5.2), (u*4.2, u*4.4), (u*4.2, u*6.0)], fill=(235, 238, 245))
    d.text((u * 7.2, u * 5.2), title, font=f_title, fill=(228, 232, 240), anchor="lm")
    # top-right: subtitle & fullscreen toggles
    lw0 = max(2, int(u * 0.3))
    icon_cc(d, w - u * 9.4, u * 5.2, u * 1.5, (220, 224, 232), lw0)
    icon_fullscreen(d, w - u * 5.4, u * 5.2, u * 1.4, (220, 224, 232), lw0)
    # bottom control bar
    bar_h = u * 12
    by0 = h - u * 2.6 - bar_h
    glass(img, (u * 2.2, by0, w - u * 2.2, h - u * 2.6), u * 2.4, 115)
    mid_y = by0 + bar_h * 0.44
    # progress
    px0, px1 = u * 5.2, w - u * 5.2
    py = by0 + bar_h * 0.78
    d.rounded_rectangle([px0, py - u*0.28, px1, py + u*0.28], radius=u*0.28, fill=(255, 255, 255, 55))
    prog = px0 + (px1 - px0) * 0.42
    d.rounded_rectangle([px0, py - u*0.28, prog, py + u*0.28], radius=u*0.28, fill=accent)
    d.ellipse([prog - u*0.7, py - u*0.7, prog + u*0.7, py + u*0.7], fill=(255, 255, 255))
    # controls row
    f_time = font(lang, "reg", int(u * 2.5))
    d.text((px0, mid_y), "23:14", font=f_time, fill=(210, 214, 224), anchor="lm")
    d.text((px1, mid_y), "55:21", font=f_time, fill=(210, 214, 224), anchor="rm")
    r = u * 1.6
    icon_play(d, w * 0.5 - u * 6, mid_y, r, (240, 243, 248))
    icon_pause(d, w * 0.5, mid_y, r, (240, 243, 248))
    # next icon
    nx = w * 0.5 + u * 6
    d.polygon([(nx - r*0.6, mid_y - r*0.6), (nx - r*0.6, mid_y + r*0.6), (nx + r*0.28, mid_y)], fill=(240,243,248))
    d.rectangle([nx + r*0.42, mid_y - r*0.62, nx + r*0.62, mid_y + r*0.62], fill=(240,243,248))

def mockup_screen(variant, lang, slide, w, h):
    """Render the inside of the device screen."""
    accent = slide["accent"]
    sky_top, sky_bottom, sun = slide["scene"]
    u = w / 100.0
    img = video_scene(w, h, sky_top, sky_bottom, sun).convert("RGB")
    d = ImageDraw.Draw(img, "RGBA")

    if variant == "hero":
        # big play button
        cx, cy, r = w // 2, int(h * 0.46), int(u * 9)
        halo = Image.new("L", img.size, 0)
        hd = ImageDraw.Draw(halo)
        hd.ellipse([cx - r*1.5, cy - r*1.5, cx + r*1.5, cy + r*1.5], fill=90)
        halo = halo.filter(ImageFilter.GaussianBlur(r * 0.5))
        img.paste(Image.new("RGB", img.size, accent), (0, 0), halo)
        d = ImageDraw.Draw(img, "RGBA")
        d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=(255, 255, 255, 235))
        icon_play(d, cx + int(r * 0.08), cy, int(r * 0.62), (24, 26, 40))
        draw_player_chrome(img, lang, accent, u)

    elif variant == "formats":
        # dim + badge grid
        dim = Image.new("RGBA", img.size, (5, 6, 14, 150))
        img.paste(dim, (0, 0), dim)
        d = ImageDraw.Draw(img, "RGBA")
        badges = ["MKV", "MP4", "AVI", "MOV", "FLV", "WMV", "TS", "WEBM", "M2TS"]
        f_b = font("en", "bold", int(u * 3.4))
        cols = 3
        bw, bh = u * 24, u * 10.5
        gap = u * 3.2
        grid_w = cols * bw + (cols - 1) * gap
        gx = (w - grid_w) / 2
        gy = h * 0.20
        for i, name in enumerate(badges):
            cx = gx + (i % cols) * (bw + gap)
            cy = gy + (i // cols) * (bh + gap)
            hl = i in (0, 1, 3)
            fill = accent if hl else (255, 255, 255, 26)
            d.rounded_rectangle([cx, cy, cx + bw, cy + bh], radius=bh * 0.32,
                                fill=fill, outline=None if hl else (255, 255, 255, 60),
                                width=max(1, int(u * 0.22)))
            tw, th = text_size(d, name, f_b)
            d.text((cx + bw / 2, cy + bh / 2 - th * 0.08), name, font=f_b,
                   fill=(16, 18, 30) if hl else (232, 236, 244), anchor="mm")
        f_hdr = font("en", "bold", int(u * 3.6))
        d.text((w / 2, gy + 3 * (bh + gap) + u * 3.4), "4K · HDR · Dolby Vision",
               font=f_hdr, fill=(255, 255, 255, 235), anchor="mm")

    elif variant == "network":
        dim = Image.new("RGBA", img.size, (6, 10, 16, 170))
        img.paste(dim, (0, 0), dim)
        d = ImageDraw.Draw(img, "RGBA")
        rows = [
            ("server", "Living Room NAS", "smb://192.168.1.10/movies", accent),
            ("server", "MacBook Pro", "webdav://192.168.1.22", (56, 189, 248)),
            ("wifi", "WiFi Upload" if lang == "en" else "WiFi 传输", "http://192.168.1.5:8080", (251, 191, 36)),
        ]
        f_n = font(lang, "demi" if lang == "en" else "bold", int(u * 3.1))
        f_s = font("en", "reg", int(u * 2.3))
        rx0, rx1 = u * 6, w - u * 6
        ry = h * 0.18
        rh = u * 15
        for kind, name, sub, col in rows:
            glass(img, (rx0, ry, rx1, ry + rh), u * 2.2, 130)
            d = ImageDraw.Draw(img, "RGBA")
            ib = [rx0 + u * 2.2, ry + rh * 0.5 - u * 2.6, rx0 + u * 2.2 + u * 5.2, ry + rh * 0.5 + u * 2.6]
            if kind == "server":
                icon_server(d, ib, col)
            else:
                icon_wifi(d, (ib[0]+ib[2])//2, (ib[1]+ib[3])//2 - int(u*0.3), u * 2.4, col, max(2, int(u*0.5)))
            tx = rx0 + u * 9.4
            d.text((tx, ry + rh * 0.32), name, font=f_n, fill=(238, 241, 247), anchor="lm")
            d.text((tx, ry + rh * 0.72), sub, font=f_s, fill=(160, 168, 184), anchor="lm")
            d.text((rx1 - u * 2.6, ry + rh * 0.5), "›", font=font("en", "reg", int(u * 4.4)),
                   fill=(150, 158, 174), anchor="rm")
            ry += rh + u * 2.6

    elif variant == "subtitles":
        draw_player_chrome(img, lang, accent, u)
        d = ImageDraw.Draw(img, "RGBA")
        # dual subtitle lines over video
        f1 = font(lang, "bold", int(u * 3.6))
        f2 = font(lang, "med" if lang == "en" else "reg", int(u * 2.8))
        line1 = "无论走多远，家永远在等你" if lang == "zh" else "Wherever you go, home awaits"
        line2 = "No matter how far, home is waiting." if lang == "zh" else "无论走多远，家永远在等你"
        cy = h * 0.62
        d.text((w / 2, cy), line1, font=f1, fill=(255, 255, 255), anchor="mm",
               stroke_width=max(2, int(u * 0.35)), stroke_fill=(10, 10, 16))
        d.text((w / 2, cy + u * 5.2), line2, font=f2, fill=lerp_rgb(accent, (255, 255, 255), 0.35),
               anchor="mm", stroke_width=max(1, int(u * 0.25)), stroke_fill=(10, 10, 16))
        # karaoke accent badge
        bw = u * 21
        d.rounded_rectangle([w/2 - bw/2, h*0.20 - u*2.4, w/2 + bw/2, h*0.20 + u*2.4],
                            radius=u*2.4, fill=(10, 12, 22, 165))
        fk = font("en", "demi", int(u * 2.6))
        d.text((w / 2, h * 0.20), "KARAOKE FX · libass", font=fk, fill=accent, anchor="mm")

    elif variant == "gestures":
        draw_player_chrome(img, lang, accent, u)
        d = ImageDraw.Draw(img, "RGBA")
        # left: brightness hint, right: volume hint, center: seek thumbnail
        lw = max(2, int(u * 0.4))
        for (cx, icon, label) in [
            (w * 0.16, "sun", "Brightness" if lang == "en" else "亮度"),
            (w * 0.84, "vol", "Volume" if lang == "en" else "音量"),
        ]:
            glass(img, (cx - u*5.4, h*0.30, cx + u*5.4, h*0.30 + u*13.5), u*2.2, 120)
            d = ImageDraw.Draw(img, "RGBA")
            icx, icy = int(cx), int(h * 0.30 + u * 3.6)
            if icon == "sun":
                icon_sun(d, icx, icy, int(u * 1.9), (240, 243, 248), lw)
            else:
                icon_vol(d, icx, icy, int(u * 1.9), (240, 243, 248), lw)
            fl = font(lang, "reg", int(u * 2.3))
            d.text((cx, h * 0.30 + u * 7.6), label, font=fl, fill=(226, 230, 238), anchor="mm")
            # vertical slider
            d.rounded_rectangle([cx - u*0.5, h*0.30 + u*9.6, cx + u*0.5, h*0.30 + u*12.8],
                                radius=u*0.5, fill=(255, 255, 255, 60))
            d.rounded_rectangle([cx - u*0.5, h*0.30 + u*10.6, cx + u*0.5, h*0.30 + u*12.8],
                                radius=u*0.5, fill=accent)
        # center seek thumbnail
        tw, th = u * 26, u * 15
        tx, ty = w / 2 - tw / 2, h * 0.24
        thumb = video_scene(int(tw), int(th), (60, 40, 90), (12, 12, 28), (255, 200, 130))
        mask = Image.new("L", (int(tw), int(th)), 0)
        ImageDraw.Draw(mask).rounded_rectangle([0, 0, int(tw)-1, int(th)-1], radius=int(u*2), fill=255)
        img.paste(thumb, (int(tx), int(ty)), mask)
        d = ImageDraw.Draw(img, "RGBA")
        d.rounded_rectangle([tx, ty, tx + tw, ty + th], radius=u * 2, outline=(255, 255, 255, 120),
                            width=max(1, int(u * 0.28)))
        ft = font("en", "demi", int(u * 2.8))
        d.text((w / 2, ty + th + u * 3.2), "31:47", font=ft, fill=(255, 255, 255), anchor="mm")

    elif variant == "pip":
        # home-screen style: icon grid + floating player window
        d = ImageDraw.Draw(img, "RGBA")
        dim = Image.new("RGBA", img.size, (8, 10, 20, 110))
        img.paste(dim, (0, 0), dim)
        d = ImageDraw.Draw(img, "RGBA")
        import random as _r
        rnd = _r.Random(3)
        cols, rows = 5, 2
        ir = u * 4.6
        gx0, gy0 = u * 9, h * 0.16
        stepx = (w - 2 * gx0 - 2 * ir) / (cols - 1)
        palette = [(255, 99, 99), (255, 176, 66), (100, 210, 130), (90, 180, 255),
                   (170, 130, 255), (255, 130, 180), (90, 220, 220), (150, 160, 180)]
        for rr in range(rows):
            for cc in range(cols):
                cx = gx0 + cc * stepx
                cy = gy0 + rr * (ir * 3.1)
                base = palette[(rr * cols + cc) % len(palette)]
                col = lerp_rgb(base, (255, 255, 255), rnd.uniform(0, 0.25))
                d.rounded_rectangle([cx - ir, cy - ir, cx + ir, cy + ir],
                                    radius=ir * 0.45, fill=col)
        # floating PiP window
        pw, ph = u * 52, u * 30
        px, py = w - u * 6 - pw, h * 0.46
        # shadow
        sh = Image.new("L", img.size, 0)
        ImageDraw.Draw(sh).rounded_rectangle([px, py + u*1.5, px + pw, py + ph + u*1.5],
                                             radius=u * 2.6, fill=150)
        sh = sh.filter(ImageFilter.GaussianBlur(u * 2))
        img.paste(Image.new("RGB", img.size, (0, 0, 0)), (0, 0), sh)
        scene = video_scene(int(pw), int(ph), sky_top, sky_bottom, sun)
        mask = Image.new("L", (int(pw), int(ph)), 0)
        ImageDraw.Draw(mask).rounded_rectangle([0, 0, int(pw)-1, int(ph)-1], radius=int(u*2.6), fill=255)
        img.paste(scene, (int(px), int(py)), mask)
        d = ImageDraw.Draw(img, "RGBA")
        d.rounded_rectangle([px, py, px + pw, py + ph], radius=u * 2.6,
                            outline=(255, 255, 255, 130), width=max(2, int(u * 0.3)))
        # mini progress + pause
        d.rounded_rectangle([px + u*2.5, py + ph - u*3.4, px + pw - u*2.5, py + ph - u*2.8],
                            radius=u*0.3, fill=(255, 255, 255, 70))
        d.rounded_rectangle([px + u*2.5, py + ph - u*3.4, px + pw*0.6, py + ph - u*2.8],
                            radius=u*0.3, fill=accent)
        icon_pause(d, px + pw - u*4.2, py + u*3.6, u*1.5, (245, 247, 250))
        fp = font(lang, "demi" if lang == "en" else "bold", int(u * 3.0))
        label = "Floating window · Background audio" if lang == "en" else "小窗播放 · 后台音频"
        d.text((w / 2, py + ph + u * 5), label, font=fp, fill=(235, 239, 246), anchor="mm")

    return img

def device_mockup(variant, lang, slide, w, h, watch=False):
    """Bezel + screen, returned as RGBA image with shadow."""
    sw = max(2, int(w * 0.028))  # bezel width
    rad = int(w * 0.10) if watch else int(w * 0.065)
    img = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    # bezel
    d.rounded_rectangle([0, 0, w - 1, h - 1], radius=rad, fill=(14, 15, 22, 255))
    d.rounded_rectangle([0, 0, w - 1, h - 1], radius=rad,
                        outline=(70, 74, 88, 255), width=max(1, w // 500))
    inner = [sw, sw, w - sw, h - sw]
    screen = mockup_screen(variant, lang, slide, inner[2] - inner[0], inner[3] - inner[1])
    mask = Image.new("L", screen.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, screen.size[0]-1, screen.size[1]-1],
                                           radius=rad - sw, fill=255)
    img.paste(screen, inner[:2], mask)
    return img

def with_shadow(mock, blur, alpha=140, offset=(0, 0)):
    w, h = mock.size
    pad = blur * 2
    out = Image.new("RGBA", (w + pad * 2, h + pad * 2), (0, 0, 0, 0))
    sh = Image.new("L", out.size, 0)
    mask = mock.split()[3]
    sh.paste(mask, (pad + offset[0], pad + offset[1]))
    sh = sh.filter(ImageFilter.GaussianBlur(blur))
    black = Image.new("RGBA", out.size, (0, 0, 0, 255))
    black.putalpha(sh.point(lambda v: v * alpha // 255))
    out = Image.alpha_composite(out, black)
    out.alpha_composite(mock, (pad, pad))
    return out, pad

# ---------------------------------------------------------------- layout
def compose(device, lang, idx):
    slide = SLIDES[idx]
    W, H = DEVICES[device]
    accent = slide["accent"]
    accent2 = slide["accent2"]
    t = slide[lang]

    # background
    bg = vgradient(W, H, (13, 15, 26), (7, 8, 16))
    glow(bg, (int(W * 0.82), int(H * 0.18)), int(min(W, H) * 0.5), accent, 60)
    glow(bg, (int(W * 0.12), int(H * 0.88)), int(min(W, H) * 0.45), accent2, 42)
    d = ImageDraw.Draw(bg, "RGBA")

    f_kicker = font(lang, "demi" if lang == "en" else "reg",
                    int(H * (0.030 if device != "watch" else 0.032)))
    f_title = font(lang, "bold", int(H * (0.096 if device == "iphone" else
                                          0.082 if device == "ipad" else 0.062)))
    f_sub = font(lang, "reg", int(H * (0.030 if device != "watch" else 0.026)))

    if device == "iphone":
        tx = int(W * 0.055)
        cy = H // 2
        # kicker with accent underline chip
        d.text((tx, cy - int(H * 0.30)), t["kicker"], font=f_kicker,
               fill=lerp_rgb(accent, (255, 255, 255), 0.25), anchor="lm")
        y = cy - int(H * 0.19)
        for line in t["title"]:
            d.text((tx, y), line, font=f_title, fill=(246, 248, 252), anchor="lm")
            y += int(H * 0.115)
        d.text((tx, y + int(H * 0.015)), t["sub"], font=f_sub,
               fill=(176, 183, 198), anchor="lm")
        # mockup
        mw, mh = int(W * 0.485), int(H * 0.74)
        mock = device_mockup(slide["variant"], lang, slide, mw, mh)
        mock, pad = with_shadow(mock, int(H * 0.045), 150, (0, int(H*0.012)))
        bg_rgba = bg.convert("RGBA")
        bg_rgba.alpha_composite(mock, (int(W * 0.94) - mw - pad, (H - mh) // 2 - pad))
        bg = bg_rgba.convert("RGB")

    elif device == "ipad":
        # centered text on top, mockup below
        ky = int(H * 0.088)
        d.text((W // 2, ky), t["kicker"], font=f_kicker,
               fill=lerp_rgb(accent, (255, 255, 255), 0.25), anchor="mm")
        y = ky + int(H * 0.075)
        for line in t["title"]:
            d.text((W // 2, y), line, font=f_title, fill=(246, 248, 252), anchor="mm")
            y += int(H * 0.088)
        d.text((W // 2, y + int(H * 0.012)), t["sub"], font=f_sub,
               fill=(176, 183, 198), anchor="mm")
        mw, mh = int(W * 0.66), int(H * 0.545)
        mock = device_mockup(slide["variant"], lang, slide, mw, mh)
        mock, pad = with_shadow(mock, int(H * 0.028), 150, (0, int(H*0.008)))
        bg_rgba = bg.convert("RGBA")
        bg_rgba.alpha_composite(mock, ((W - mw) // 2 - pad, H - int(H * 0.045) - mh - pad))
        bg = bg_rgba.convert("RGB")

    else:  # watch
        d.text((W // 2, int(H * 0.075)), t["watch_kicker"], font=f_kicker,
               fill=lerp_rgb(accent, (255, 255, 255), 0.25), anchor="mm")
        y = int(H * 0.135)
        for line in t["watch_title"]:
            d.text((W // 2, y), line, font=f_title, fill=(246, 248, 252), anchor="mm")
            y += int(H * 0.070)
        mw = int(W * 0.62)
        mh = int(mw * 1.22)
        mock = device_mockup(slide["variant"], lang, slide, mw, mh, watch=True)
        mock, pad = with_shadow(mock, int(W * 0.05), 150, (0, int(H*0.01)))
        bg_rgba = bg.convert("RGBA")
        bg_rgba.alpha_composite(mock, ((W - mw) // 2 - pad, H - int(H * 0.05) - mh - pad))
        bg = bg_rgba.convert("RGB")

    return bg

# ---------------------------------------------------------------- main
def main():
    out_root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "output")
    count = 0
    for lang in ("zh", "en"):
        for device in DEVICES:
            od = os.path.join(out_root, lang, device)
            os.makedirs(od, exist_ok=True)
            for i in range(6):
                img = compose(device, lang, i)
                p = os.path.join(od, f"{i+1:02d}_{SLIDES[i]['variant']}.png")
                img.save(p, "PNG")
                count += 1
                print("saved", p)
    print("total:", count)

if __name__ == "__main__":
    main()
