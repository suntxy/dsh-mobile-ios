#!/usr/bin/env python3
"""Generates the dsh mobile AppIcon set (default / dark / tinted) without alpha channel."""
import numpy as np
from PIL import Image, ImageDraw, ImageFilter

S = 2
W = 1024 * S


def make_icon(mode):
    yy, xx = np.mgrid[0:W, 0:W].astype(np.float32) / S
    if mode == 'light':
        top, bot = (13, 18, 36), (5, 6, 10)
        win_top, win_bot = (25, 31, 50), (12, 16, 27)
        border, divider = (46, 58, 92), (40, 50, 78)
        dots = [(255, 95, 87), (254, 188, 46), (40, 200, 64)]
        chev1, chev2 = (196, 210, 255), (255, 255, 255)
        und1, und2 = (77, 107, 254), (120, 145, 255)
        status = (48, 209, 88)
        glow1, glow2 = (77, 107, 254, 0.42), (170, 120, 255, 0.18)
        dot_color = (255, 255, 255, 0.035)
    elif mode == 'dark':
        top, bot = (4, 2, 10), (0, 0, 0)
        win_top, win_bot = (22, 26, 40), (8, 10, 16)
        border, divider = (58, 68, 102), (44, 52, 78)
        dots = [(255, 106, 97), (255, 200, 74), (58, 210, 86)]
        chev1, chev2 = (176, 194, 255), (240, 245, 255)
        und1, und2 = (77, 107, 254), (140, 162, 255)
        status = (52, 220, 96)
        glow1, glow2 = (77, 107, 254, 0.30), (150, 90, 255, 0.12)
        dot_color = (255, 255, 255, 0.04)
    else:  # tinted: grayscale for iOS 18 tinted icons
        top, bot = (0, 0, 0), (8, 8, 8)
        win_top, win_bot = (34, 34, 34), (18, 18, 18)
        border, divider = (84, 84, 84), (70, 70, 70)
        dots = [(110, 110, 110), (140, 140, 140), (170, 170, 170)]
        chev1, chev2 = (230, 230, 230), (255, 255, 255)
        und1, und2 = (150, 150, 150), (205, 205, 205)
        status = (225, 225, 225)
        glow1, glow2 = (255, 255, 255, 0.10), (255, 255, 255, 0.05)
        dot_color = (255, 255, 255, 0.05)

    t = (yy / 1024.0)[..., None]
    arr = np.array(top, dtype=np.float32) * (1 - t) + np.array(bot, dtype=np.float32) * t
    for (cx, cy), rad, (gr, gg, gb, ga) in [((300, 170), 780, glow1), ((840, 900), 700, glow2)]:
        dist = np.sqrt((xx - cx) ** 2 + (yy - cy) ** 2) / rad
        w = np.clip(1 - dist, 0, 1) ** 2 * ga
        arr = arr * (1 - w[..., None]) + np.array([gr, gg, gb], dtype=np.float32) * w[..., None]
    grid = ((xx.astype(int) % 56 == 28) & (yy.astype(int) % 56 == 28)).astype(np.float32) * dot_color[3]
    arr = arr * (1 - grid[..., None]) + np.array([255, 255, 255], dtype=np.float32) * grid[..., None]
    img = Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8), 'RGB').convert('RGBA')

    def sc(v):
        return int(round(v * S))

    # shadow under window
    sh = Image.new('RGBA', (W, W), (0, 0, 0, 0))
    ImageDraw.Draw(sh).rounded_rectangle([sc(150), sc(250), sc(874), sc(842)], radius=sc(104), fill=(0, 0, 0, 150))
    img = Image.alpha_composite(img, sh.filter(ImageFilter.GaussianBlur(sc(34))))

    # window card gradient + border
    card_mask = Image.new('L', (W, W), 0)
    ImageDraw.Draw(card_mask).rounded_rectangle([sc(156), sc(216), sc(868), sc(808)], radius=sc(96), fill=255)
    wy = np.clip((yy - 216) / (808 - 216), 0, 1)[..., None]
    card_rgb = np.array(win_top, dtype=np.float32) * (1 - wy) + np.array(win_bot, dtype=np.float32) * wy
    sheen = np.clip(1 - (yy - 216) / 240, 0, 1) ** 2 * 16
    card = Image.fromarray(np.clip(card_rgb + sheen[..., None], 0, 255).astype(np.uint8), 'RGB').convert('RGBA')
    card.putalpha(card_mask)
    img = Image.alpha_composite(img, card)
    d = ImageDraw.Draw(img)
    d.rounded_rectangle([sc(156), sc(216), sc(868), sc(808)], radius=sc(96), outline=border + (255,), width=sc(4))
    d.line([sc(250), sc(220), sc(774), sc(220)], fill=(255, 255, 255, 26), width=sc(2))

    # title bar + traffic lights
    d.line([sc(196), sc(314), sc(828), sc(314)], fill=divider + (255,), width=sc(3))
    for cx, col in zip([232, 290, 348], dots):
        d.ellipse([sc(cx - 17), sc(247), sc(cx + 17), sc(281)], fill=col + (255,))

    # glow behind glyph
    gl = Image.new('RGBA', (W, W), (0, 0, 0, 0))
    gd = ImageDraw.Draw(gl)
    glow_col = glow1[:3]
    gd.line([(sc(300), sc(414)), (sc(430), sc(506)), (sc(300), sc(598))], fill=glow_col + (110,), width=sc(58), joint='curve')
    gd.rounded_rectangle([sc(486), sc(542), sc(728), sc(600)], radius=sc(29), fill=glow_col + (110,))
    img = Image.alpha_composite(img, gl.filter(ImageFilter.GaussianBlur(sc(26))))

    def stroke(points, color, width):
        nonlocal img
        layer = Image.new('RGBA', (W, W), (0, 0, 0, 0))
        ld = ImageDraw.Draw(layer)
        pts = [(sc(x), sc(y)) for x, y in points]
        ld.line(pts, fill=color + (255,), width=sc(width), joint='curve')
        r = width / 2
        for px, py in pts:
            ld.ellipse([px - sc(r), py - sc(r), px + sc(r), py + sc(r)], fill=color + (255,))
        img = Image.alpha_composite(img, layer)

    # chevron `>`
    stroke([(300, 414), (430, 506), (300, 598)], chev1, 58)
    stroke([(312, 444), (400, 506), (312, 568)], chev2, 22)

    # underscore `_` with horizontal gradient
    mask = Image.new('L', (W, W), 0)
    ImageDraw.Draw(mask).rounded_rectangle([sc(486), sc(542), sc(728), sc(600)], radius=sc(29), fill=255)
    bx = np.clip((xx - 486) / (728 - 486), 0, 1)[..., None]
    bar_rgb = np.array(und1, dtype=np.float32) * (1 - bx) + np.array(und2, dtype=np.float32) * bx
    bar = Image.fromarray(np.clip(bar_rgb, 0, 255).astype(np.uint8), 'RGB').convert('RGBA')
    bar.putalpha(mask)
    img = Image.alpha_composite(img, bar)

    # connected status dot on the card's top-right corner
    d = ImageDraw.Draw(img)
    d.ellipse([sc(796), sc(192), sc(880), sc(276)], fill=bot + (255,))
    d.ellipse([sc(806), sc(202), sc(870), sc(266)], fill=status + (255,))
    d.ellipse([sc(820), sc(212), sc(842), sc(234)], fill=(255, 255, 255, 70))

    return img.convert('RGB').resize((1024, 1024), Image.LANCZOS)


if __name__ == '__main__':
    out = 'DshMobile/Assets.xcassets/AppIcon.appiconset'
    for mode, name in [('light', 'AppIcon-1024.png'), ('dark', 'AppIcon-1024-dark.png'), ('tinted', 'AppIcon-1024-tinted.png')]:
        im = make_icon(mode)
        im.save(f'{out}/{name}', 'PNG', optimize=True)
        print(name, im.size, im.mode)
