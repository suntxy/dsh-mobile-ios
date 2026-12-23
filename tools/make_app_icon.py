#!/usr/bin/env python3
"""Aurora Whale — AppIcon generator for DSH Mobile.

Replaces the old terminal-window icon (window card, ``>_`` prompt, traffic lights)
with an original whale mark: a chubby, friendly whale facing left, with a raised
two-lobed fluke, a clear smile, a dark eye with a catchlight, a small pectoral fin
and a blowhole fountain with three droplets.

Design
------
* Concept: "Aurora Whale" — a whale surfacing in a midnight lagoon under an
  aurora. The palette deliberately leaves DeepSeek's blue-on-white alone:
  mint → aqua → periwinkle gradient (``#C6FFE4`` → ``#3ED9E2`` → ``#B793FF``)
  on a deep teal-to-indigo night sea (``#062F38`` → ``#1E1148``), with a soft
  teal/violet halo and rim light.
* The whole mark (whale + droplets) is auto-fitted into an 800×690 px box centred
  on a 1024×1024 canvas, so the subject keeps >100 px safe margin on every side.
* Flat vector-style shapes, no text, no terminal imagery, no noise; a ±0.5 LSB
  deterministic dither is added only to keep the smooth gradients band-free.
* Drawn at 4× supersampling (4096²) and downsampled with Lanczos.

Outputs (all 1024×1024, RGB, opaque — colour type 2, no alpha channel)
---------------------------------------------------------------------
* ``AppIcon-1024.png``        — default ("light" appearance slot): aurora lagoon
* ``AppIcon-1024-dark.png``   — dark appearance: near-black ocean, neon whale
* ``AppIcon-1024-tinted.png`` — iOS 18 tinted appearance: grayscale luminance map
* ``verification/ios-fixes-0.4.13/icon-preview.png`` — 1024 preview of the default
``Contents.json`` is read (and validated) only; its references stay unchanged.

Usage
-----
    python3 ios/tools/make_app_icon.py            # write icons + preview, then validate
    python3 ios/tools/make_app_icon.py --check-only   # validate existing files only
    python3 ios/tools/make_app_icon.py --out DIR [--preview PATH | --no-preview]

Requires only Pillow and numpy.
"""
from __future__ import annotations

import argparse
import json
import math
import shutil
import struct
import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

# --------------------------------------------------------------------------------------
# canvas / paths
# --------------------------------------------------------------------------------------
W = 1024            # final icon edge
S = 4               # supersampling factor
N = W * S           # working canvas edge (4096)

HERE = Path(__file__).resolve()
IOS_DIR = HERE.parent.parent
REPO_ROOT = IOS_DIR.parent
DEFAULT_OUT = IOS_DIR / "DshMobile" / "Assets.xcassets" / "AppIcon.appiconset"
DEFAULT_PREVIEW = REPO_ROOT / "verification" / "ios-fixes-0.4.13" / "icon-preview.png"

MODES = [
    ("light", "AppIcon-1024.png"),
    ("dark", "AppIcon-1024-dark.png"),
    ("tinted", "AppIcon-1024-tinted.png"),
]

# Subject fit box (design px on the 1024 canvas). The full mark is 796×676 before
# fitting, so max_w=800 binds and the fit scale is ~1.005; the auto-fit below keeps
# the mark centred at (512, 510) with >110 px safe margin left/right and >165 px up/down.
FIT_MAX_W = 800
FIT_MAX_H = 690
FIT_CX = 512.0
FIT_CY = 512.0
FIT_SHIFT_Y = -2.0


# --------------------------------------------------------------------------------------
# geometry helpers (design space = 1024 px canvas, rendered at S× for supersampling)
# --------------------------------------------------------------------------------------
def cubic(p0, p1, p2, p3, n=160):
    """Sample a cubic Bezier curve into an (n, 2) array."""
    a, b, c, d = (np.asarray(p, dtype=np.float64) for p in (p0, p1, p2, p3))
    t = np.linspace(0.0, 1.0, n)[:, None]
    return ((1 - t) ** 3) * a + 3 * ((1 - t) ** 2) * t * b + 3 * (1 - t) * (t ** 2) * c + (t ** 3) * d


def leaf_poly(base, tip, half_w, bend=0.0, n=80):
    """A rounded petal polygon from *base* to *tip* (used for the pectoral fin)."""
    b = np.asarray(base, dtype=np.float64)
    t = np.asarray(tip, dtype=np.float64)
    ax = t - b
    L = float(np.linalg.norm(ax))
    u = ax / L
    nrm = np.array([-u[1], u[0]])
    c1 = b + u * L * 0.20 + nrm * (half_w + bend)
    c2 = b + u * L * 0.60 + nrm * (half_w + bend)
    c3 = b + u * L * 0.60 - nrm * (half_w - bend)
    c4 = b + u * L * 0.20 - nrm * (half_w - bend)
    return np.vstack([cubic(b, c1, c2, t, n), cubic(t, c3, c4, b, n)])


def drop_poly(tip, center, r, n=96):
    """A teardrop: circle of radius r at *center* with a pointed tip on top."""
    cx, cy = center
    tx, ty = tip
    d = math.hypot(tx - cx, ty - cy)
    phi = math.atan2(ty - cy, tx - cx)
    alpha = math.acos(max(-1.0, min(1.0, r / d)))
    ang = np.linspace(phi + alpha, phi + 2 * math.pi - alpha, n)
    arc = np.column_stack([cx + r * np.cos(ang), cy + r * np.sin(ang)])
    return np.vstack([[[tx, ty]], arc])


def _poly(img, pts, fill=255):
    """Fill a polygon given in design coordinates onto an S× mask."""
    ImageDraw.Draw(img).polygon([(float(x) * S, float(y) * S) for x, y in pts], fill=fill)


class Masks:
    """Grayscale (L) masks for every part of the artwork, at N×N (4096²)."""

    def __init__(self):
        self.sil = Image.new("L", (N, N), 0)     # whole whale silhouette
        self.body = Image.new("L", (N, N), 0)
        self.stem = Image.new("L", (N, N), 0)    # tail stalk
        self.fluke = Image.new("L", (N, N), 0)   # two-lobed tail fin
        self.fin = Image.new("L", (N, N), 0)     # pectoral fin
        self.belly = Image.new("L", (N, N), 0)   # light belly patch
        self.grooves = Image.new("L", (N, N), 0) # two throat grooves
        self.eye = Image.new("L", (N, N), 0)
        self.eye_hi = Image.new("L", (N, N), 0)
        self.gloss = Image.new("L", (N, N), 0)   # soft highlight on the back
        self.mouth = Image.new("L", (N, N), 0)   # dark smile arc
        self.cheek = Image.new("L", (N, N), 0)   # soft warm cheek blush
        self.spout = Image.new("L", (N, N), 0)   # water jet from the blowhole
        self.drops = Image.new("L", (N, N), 0)   # three droplets


def build_masks() -> Masks:
    """Draw every shape of the whale once, as anti-aliasable masks at 4× scale.

    The coordinates below are a hand-tuned design in a 1024 px space; the final
    position/scale is decided by :func:`fit_masks`.
    """
    m = Masks()

    # ---- body: big rounded head at left, full belly, tapering to the peduncle -----
    body = np.vstack([
        cubic((174, 600), (166, 470), (246, 366), (412, 360)),   # nose → top of head
        cubic((412, 360), (548, 356), (664, 416), (754, 518)),   # back → peduncle
        cubic((754, 518), (772, 560), (762, 614), (724, 646)),   # peduncle end
        cubic((724, 646), (676, 766), (506, 826), (358, 810)),   # belly
        cubic((358, 810), (236, 796), (168, 716), (174, 600)),   # chin → nose
    ])
    _poly(m.body, body)

    # ---- tail stalk: tapered stroke along a cubic, sweeping up to the fluke --------
    stem_pts = cubic((660, 604), (750, 640), (806, 590), (826, 470), 150)
    d = ImageDraw.Draw(m.stem)
    for i, (x, y) in enumerate(stem_pts):
        t = i / (len(stem_pts) - 1)
        w = 158 * (1 - t) ** 1.15 + 70 * t
        r = w / 2
        d.ellipse([(x - r) * S, (y - r) * S, (x + r) * S, (y + r) * S], fill=255)

    # ---- fluke: a wide two-lobed "wing" tail with rounded tips and a soft notch -----
    outer_l = cubic((790, 484), (752, 452), (692, 412), (698, 334), 70)
    inner_l = cubic((746, 288), (786, 332), (812, 368), (822, 404), 60)
    inner_r = cubic((838, 402), (850, 366), (884, 326), (920, 288), 60)
    outer_r = cubic((962, 324), (964, 402), (902, 452), (864, 484), 70)
    fl = np.vstack([outer_l, inner_l, inner_r, outer_r, [[844, 536], [806, 536]]])
    _poly(m.fluke, fl)
    fd = ImageDraw.Draw(m.fluke)
    for cx, cy, r in [(720, 308, 30), (938, 302, 29), (826, 410, 15)]:   # rounded tips + notch
        fd.ellipse([(cx - r) * S, (cy - r) * S, (cx + r) * S, (cy + r) * S], fill=255)

    # ---- blowhole spout: three tapered streams up to the droplets -------------------
    spd = ImageDraw.Draw(m.spout)
    for pts, w0, w1 in [
        (cubic((447, 376), (444, 342), (446, 306), (446, 292), 40), 22, 14),   # centre jet
        (cubic((447, 376), (420, 352), (392, 322), (376, 294), 40), 20, 9),    # left arc
        (cubic((447, 376), (480, 354), (508, 330), (524, 306), 40), 20, 9),    # right arc
    ]:
        for i, (x, y) in enumerate(pts):
            tt = i / (len(pts) - 1)
            r = 0.5 * (w0 * (1 - tt) + w1 * tt)
            spd.ellipse([(x - r) * S, (y - r) * S, (x + r) * S, (y + r) * S], fill=255)

    # ---- pectoral fin: tucked below the belly --------------------------------------
    _poly(m.fin, leaf_poly((432, 706), (524, 842), 44, bend=14))
    fd2 = ImageDraw.Draw(m.fin)
    fd2.ellipse([(524 - 18) * S, (842 - 18) * S, (524 + 18) * S, (842 + 18) * S], fill=255)

    # ---- belly: everything below the long "smile" boundary line ---------------------
    b1 = cubic((174, 600), (250, 684), (394, 728), (548, 738), 80)
    b2 = cubic((548, 738), (652, 728), (722, 696), (758, 652), 60)
    region = np.vstack([b1, b2, [[792, 960], [80, 960], [80, 600]]])
    _poly(m.belly, region)

    # two throat grooves, parallel to the boundary (humpback-style detail; clipped to belly)
    for off, w in [(44, 10), (84, 8)]:
        pts = np.vstack([b1, b2]) + np.array([0.0, off])
        d = ImageDraw.Draw(m.grooves)
        d.line([(float(x) * S, float(y) * S) for x, y in pts], fill=255, width=int(w * S), joint="curve")
        for px, py in (pts[0], pts[-1]):
            rr = w * S / 2
            d.ellipse([px * S - rr, py * S - rr, px * S + rr, py * S + rr], fill=255)

    # ---- smile: bold dark arc with round tapered caps --------------------------------
    mpts = cubic((204, 646), (248, 690), (304, 706), (376, 694), 60)
    d = ImageDraw.Draw(m.mouth)
    for i, (x, y) in enumerate(mpts):
        t = i / (len(mpts) - 1)
        r = 10.5 - 2.5 * t
        d.ellipse([(x - r) * S, (y - r) * S, (x + r) * S, (y + r) * S], fill=255)

    # soft warm cheek blush
    d = ImageDraw.Draw(m.cheek)
    d.ellipse([(356 - 34) * S, (592 - 24) * S, (356 + 34) * S, (592 + 24) * S], fill=255)

    # ---- highlight on the back -------------------------------------------------------
    gpts = cubic((238, 520), (254, 452), (294, 408), (358, 384), 50)
    d = ImageDraw.Draw(m.gloss)
    for i, (x, y) in enumerate(gpts):
        t = i / (len(gpts) - 1)
        r = 3 + 9 * math.sin(math.pi * t) ** 0.8
        d.ellipse([(x - r) * S, (y - r) * S, (x + r) * S, (y + r) * S], fill=255)

    # ---- eye: deep navy oval + two catchlights ---------------------------------------
    eye_c, eye_r = (305, 520), (31, 34)
    hi_c, hi_r = (294, 507), 11
    hi2_c, hi2_r = (318, 537), 4.5
    d = ImageDraw.Draw(m.eye)
    d.ellipse([(eye_c[0] - eye_r[0]) * S, (eye_c[1] - eye_r[1]) * S,
               (eye_c[0] + eye_r[0]) * S, (eye_c[1] + eye_r[1]) * S], fill=255)
    d = ImageDraw.Draw(m.eye_hi)
    d.ellipse([(hi_c[0] - hi_r) * S, (hi_c[1] - hi_r) * S, (hi_c[0] + hi_r) * S, (hi_c[1] + hi_r) * S], fill=255)
    d.ellipse([(hi2_c[0] - hi2_r) * S, (hi2_c[1] - hi2_r) * S, (hi2_c[0] + hi2_r) * S, (hi2_c[1] + hi2_r) * S], fill=190)

    # ---- three droplets: tall centre drop + two flanking drops ----------------------
    for tip, c, r in [((446, 190), (446, 268), 30), ((372, 228), (373, 282), 21), ((526, 254), (522, 302), 17)]:
        _poly(m.drops, drop_poly(tip, c, r))

    # ---- derive composite masks ------------------------------------------------------
    for im in (m.body, m.stem, m.fluke, m.fin):                     # whale silhouette
        m.sil = Image.fromarray(np.maximum(np.asarray(m.sil), np.asarray(im)), "L")

    def _and(a, b):
        return Image.fromarray(
            ((np.asarray(a).astype(np.uint16) * np.asarray(b).astype(np.uint16)) // 255).astype(np.uint8), "L")

    m.belly = _and(m.belly, m.body)         # belly patch clipped to the body
    m.grooves = _and(m.grooves, m.belly)    # throat grooves clipped to the belly
    m.gloss = _and(m.gloss, m.body)         # gloss clipped to the body
    return m


# --------------------------------------------------------------------------------------
# fit & downsample
# --------------------------------------------------------------------------------------
def fit_masks(m, max_w=FIT_MAX_W, max_h=FIT_MAX_H, cx=FIT_CX, cy=FIT_CY, shift_y=FIT_SHIFT_Y):
    """Scale + centre the whole mark (whale + spout + droplets) inside the safe box.

    Returns ({name: float32 H×W mask in 0..1 at 1024²}, fit_info).
    """
    union = np.maximum(np.asarray(m.sil), np.asarray(m.drops))
    small = Image.fromarray(union, "L").resize((256, 256), Image.BILINEAR)
    ys, xs = np.where(np.asarray(small) > 24)
    x0, x1 = xs.min() / 256 * W, (xs.max() + 1) / 256 * W
    y0, y1 = ys.min() / 256 * W, (ys.max() + 1) / 256 * W
    bw, bh = x1 - x0, y1 - y0
    s = min(max_w / bw, max_h / bh)
    ox = cx - (x0 + x1) / 2 * s
    oy = cy + shift_y - (y0 + y1) / 2 * s
    # out = in * s + o ; PIL's AFFINE maps output -> input (high-res input is design * S)
    coeff = (1 / s, 0, -ox * S / s, 0, 1 / s, -oy * S / s)
    out = {}
    for k, im in vars(m).items():
        im2 = im if k == "drops" else im.transform((N, N), Image.AFFINE, coeff, resample=Image.BICUBIC)
        out[k] = np.asarray(im2.resize((W, W), Image.LANCZOS), dtype=np.float32) / 255.0
    info = dict(scale=float(s), ox=float(ox), oy=float(oy),
                design_bbox=(float(x0), float(y0), float(x1), float(y1)))
    return out, info


# --------------------------------------------------------------------------------------
# colour utilities
# --------------------------------------------------------------------------------------
def hexc(h):
    h = h.lstrip("#")
    return np.array([int(h[i:i + 2], 16) for i in (0, 2, 4)], dtype=np.float32)


def multi_stop(stops, t):
    """Piecewise-linear gradient through [(position, rgb_array), ...] for a 0..1 field."""
    t = np.clip(t, 0.0, 1.0)
    out = np.zeros(t.shape + (3,), dtype=np.float32)
    for i in range(len(stops) - 1):
        t0, c0 = stops[i]
        t1, c1 = stops[i + 1]
        if i == 0:
            w = np.clip((t - t0) / max(1e-6, t1 - t0), 0, 1)
            out = c0[None, None, :] * (1 - w[..., None]) + c1[None, None, :] * w[..., None]
        else:
            w = np.clip((t - t0) / max(1e-6, t1 - t0), 0, 1)[..., None]
            out = out * (1 - w) + c1[None, None, :] * w
    return out


def smoothstep(e0, e1, x):
    t = np.clip((x - e0) / (e1 - e0), 0, 1)
    return t * t * (3 - 2 * t)


# --------------------------------------------------------------------------------------
# palettes: default ("light" slot = aurora lagoon), dark, tinted (grayscale)
# --------------------------------------------------------------------------------------
PALETTES = {
    # default: deep midnight lagoon (teal → indigo) with a mint → aqua → periwinkle whale
    "light": dict(
        bg=[(0.0, hexc("#062F38")), (0.34, hexc("#071E32")), (0.66, hexc("#11163A")), (1.0, hexc("#1E1148"))],
        bg_glows=[((240, 200), 780, hexc("#12B7A6"), 0.40),
                  ((830, 880), 820, hexc("#5B3BF2"), 0.42),
                  ((900, 160), 560, hexc("#2B3FD0"), 0.18)],
        halo_strength=0.55, halo_alpha=0.13,
        whale=[(0.0, hexc("#C6FFE4")), (0.22, hexc("#7CF2D2")), (0.46, hexc("#3ED9E2")),
               (0.68, hexc("#57B7F8")), (0.86, hexc("#8F8BFF")), (1.0, hexc("#B793FF"))],
        whale_shade=0.94,
        belly=[(0.0, hexc("#FAFFFB")), (0.45, hexc("#DEFFF1")), (1.0, hexc("#B8F3FF"))],
        fin=[(0.0, hexc("#35C4C6")), (1.0, hexc("#6D8FF2"))],
        eye=hexc("#061630"), eye_hi=hexc("#FFFFFF"),
        drop=[(0.22, hexc("#F5FFFA")), (0.36, hexc("#9FF5EC"))],
        groove=hexc("#2AA3B8"), groove_a=0.34,
        gloss_a=0.32,
        rim=hexc("#E9FFF7"), rim_a=0.42,
        mouth=hexc("#08172E"), cheek=hexc("#FF9E9E"), cheek_a=0.22,
        glow_color=(hexc("#35E8C8"), hexc("#8A7CFF")), halo_col=(hexc("#2BD9C9"), hexc("#7566FF")),
    ),
    # dark: near-black ocean, brighter neon aurora whale
    "dark": dict(
        bg=[(0.0, hexc("#031014")), (0.38, hexc("#040B14")), (0.68, hexc("#080A1D")), (1.0, hexc("#0D0822"))],
        bg_glows=[((240, 200), 760, hexc("#0E8F86"), 0.34),
                  ((830, 880), 800, hexc("#4A2BE0"), 0.36),
                  ((900, 160), 560, hexc("#1E2FB8"), 0.16)],
        halo_strength=0.66, halo_alpha=0.13,
        whale=[(0.0, hexc("#D2FFF2")), (0.22, hexc("#7BFFE6")), (0.46, hexc("#3BE7F2")),
               (0.68, hexc("#5FBCFF")), (0.86, hexc("#9C96FF")), (1.0, hexc("#C5A2FF"))],
        whale_shade=0.96,
        belly=[(0.0, hexc("#FFFFFF")), (0.45, hexc("#E6FFF6")), (1.0, hexc("#C4F6FF"))],
        fin=[(0.0, hexc("#2FD3D4")), (1.0, hexc("#7488F8"))],
        eye=hexc("#04101F"), eye_hi=hexc("#FFFFFF"),
        drop=[(0.22, hexc("#FBFFFD")), (0.36, hexc("#A8FFF1"))],
        groove=hexc("#1E9FB6"), groove_a=0.38,
        gloss_a=0.36,
        rim=hexc("#F0FFFA"), rim_a=0.48,
        mouth=hexc("#04101F"), cheek=hexc("#FF9E9E"), cheek_a=0.20,
        glow_color=(hexc("#2FF0D0"), hexc("#8E7CFF")), halo_col=(hexc("#2BE6D4"), hexc("#7B6CFF")),
    ),
    # tinted: grayscale luminance map for iOS 18 tinted icons (system applies the tint)
    "tinted": dict(
        bg=[(0.0, hexc("#050505")), (0.4, hexc("#070707")), (0.7, hexc("#0B0B0B")), (1.0, hexc("#111111"))],
        bg_glows=[((240, 200), 760, hexc("#2C2C2C"), 0.55),
                  ((830, 880), 800, hexc("#262626"), 0.55),
                  ((900, 160), 560, hexc("#1E1E1E"), 0.25)],
        halo_strength=0.42, halo_alpha=0.16,
        whale=[(0.0, hexc("#FFFFFF")), (0.30, hexc("#F2F2F2")), (0.58, hexc("#D6D6D6")),
               (0.82, hexc("#BDBDBD")), (1.0, hexc("#B0B0B0"))],
        whale_shade=0.98,
        belly=[(0.0, hexc("#FFFFFF")), (0.5, hexc("#F4F4F4")), (1.0, hexc("#E2E2E2"))],
        fin=[(0.0, hexc("#9A9A9A")), (1.0, hexc("#787878"))],
        eye=hexc("#070707"), eye_hi=hexc("#FFFFFF"),
        drop=[(0.22, hexc("#FFFFFF")), (0.36, hexc("#DCDCDC"))],
        groove=hexc("#6E6E6E"), groove_a=0.50,
        gloss_a=0.50,
        rim=hexc("#FFFFFF"), rim_a=0.45,
        mouth=hexc("#070707"), cheek=hexc("#FFFFFF"), cheek_a=0.0,
        glow_color=(hexc("#C8C8C8"), hexc("#A0A0A0")), halo_col=(hexc("#AAAAAA"), hexc("#888888")),
    ),
}


# --------------------------------------------------------------------------------------
# composition
# --------------------------------------------------------------------------------------
def render(mode: str, cached=None):
    """Render one appearance mode. Returns (PIL RGB image, masks dict, fit info)."""
    if cached is None:
        cached = fit_masks(build_masks())
    M, fit = cached
    P = PALETTES[mode]
    yy, xx = np.mgrid[0:W, 0:W].astype(np.float32)
    x, y = xx, yy

    # ---- background: diagonal night-sea gradient + soft radial aurora glows ---------
    t = np.clip((0.58 * x + 0.62 * y) / (0.58 * W + 0.62 * W), 0, 1)
    arr = multi_stop(P["bg"], t)
    for (gx, gy), rad, col, strength in P["bg_glows"]:
        d = np.sqrt((x - gx) ** 2 + (y - gy) ** 2) / rad
        w = np.clip(1 - d, 0, 1) ** 2 * strength
        arr = arr * (1 - w[..., None]) + col[None, None, :] * w[..., None]
    vd = np.sqrt((x - 512) ** 2 + (y - 512) ** 2) / 725.0            # gentle vignette
    arr *= (1 - 0.22 * np.clip(vd - 0.55, 0, 1.2) ** 1.2)[..., None]

    # ---- halo disc behind the whale ---------------------------------------------------
    hc, hc2 = P["halo_col"]
    dd = np.sqrt((x - 512) ** 2 + (y - 500) ** 2)
    disc = 1 - smoothstep(372, 408, dd)
    hgrad = np.clip((x - 190) / 640.0, 0, 1)
    hcol = hc[None, None, :] * (1 - hgrad[..., None]) + hc2[None, None, :] * hgrad[..., None]
    ha = disc * P["halo_alpha"]
    arr = arr * (1 - ha[..., None]) + hcol * ha[..., None]

    # ---- outer glow from the silhouette (screen blend) ---------------------------------
    gm = np.maximum(M["sil"], M["drops"] * 0.55)
    g = np.asarray(Image.fromarray((gm * 255).astype(np.uint8), "L").filter(ImageFilter.GaussianBlur(46)),
                   dtype=np.float32) / 255.0
    g = g * P["halo_strength"]
    gc, gc2 = P["glow_color"]
    gg = np.clip((x - 150) / 700.0, 0, 1)
    gcol = gc[None, None, :] * (1 - gg[..., None]) + gc2[None, None, :] * gg[..., None]
    arr = 255 - (255 - arr) * (1 - np.clip(g[..., None] * gcol / 255.0, 0, 1))

    # ---- whale body: mint (head, lower-left) → aqua → periwinkle (tail, upper-right) ----
    u = 0.80 * np.clip((x - 160) / 700.0, 0, 1) + 0.20 * np.clip((y - 230) / 600.0, 0, 1)
    u = np.clip((u - 0.08) / 0.84, 0, 1)
    body_col = multi_stop(P["whale"], u)
    shade = 1.0 - (1.0 - P["whale_shade"]) * np.clip((y - 430) / 400.0, 0, 1)   # subtle volume
    body_col = body_col * shade[..., None]
    sheen = np.exp(-((y - 360) / 130.0) ** 2) * 0.06                            # soft top sheen
    body_col = body_col + (255 - body_col) * sheen[..., None]

    sil = M["sil"]
    arr = arr * (1 - sil[..., None]) + body_col * sil[..., None]

    # ---- belly (paler, so the mouth boundary reads as a smile) --------------------------
    belly_col = multi_stop(P["belly"],
                           np.clip((x - 180) / 700.0, 0, 1) * 0.75 + np.clip((y - 620) / 260.0, 0, 1) * 0.25)
    bm = M["belly"]
    arr = arr * (1 - bm[..., None]) + belly_col * bm[..., None]

    # ---- throat grooves -----------------------------------------------------------------
    ga = M["grooves"][..., None] * P["groove_a"]
    arr = arr * (1 - ga) + P["groove"][None, None, :] * ga

    # ---- pectoral fin (darker teal → indigo, reads as a separate limb) ------------------
    fa = M["fin"][..., None]
    fcol = multi_stop(P["fin"], np.clip((x - 420) / 150.0, 0, 1))
    arr = arr * (1 - fa) + fcol * fa

    # ---- rim light along the upper-left silhouette edge ---------------------------------
    er = Image.fromarray((sil * 255).astype(np.uint8), "L").filter(ImageFilter.MinFilter(9))
    er = np.asarray(er.resize((W, W), Image.BILINEAR), dtype=np.float32) / 255.0
    rim = np.clip(sil - er, 0, 1)
    rim = np.asarray(Image.fromarray((rim * 255).astype(np.uint8), "L").filter(ImageFilter.GaussianBlur(1.2)),
                     dtype=np.float32) / 255.0
    rw = rim * P["rim_a"] * np.clip(1 - (x - 260) / 620.0, 0, 1) * np.clip(1.2 - (y - 300) / 520.0, 0, 1)
    arr = arr * (1 - rw[..., None]) + P["rim"][None, None, :] * rw[..., None]

    # ---- gloss highlight on the back ----------------------------------------------------
    if P["gloss_a"] > 0:
        gl = M["gloss"][..., None] * P["gloss_a"]
        arr = arr * (1 - gl) + 255 * gl

    # ---- eye ------------------------------------------------------------------------------
    ea = M["eye"][..., None]
    arr = arr * (1 - ea) + P["eye"][None, None, :] * ea
    ha = M["eye_hi"][..., None]
    arr = arr * (1 - ha) + P["eye_hi"][None, None, :] * ha

    # ---- smile + cheek ---------------------------------------------------------------------
    mo = M["mouth"][..., None]
    arr = arr * (1 - mo) + P["mouth"][None, None, :] * mo
    if P["cheek_a"] > 0:
        ch = M["cheek"][..., None] * P["cheek_a"]
        arr = arr * (1 - ch) + P["cheek"][None, None, :] * ch

    # ---- spout streams + three droplets ------------------------------------------------------
    dcol = multi_stop(P["drop"], np.clip((y - 190) / 150.0, 0, 1))
    sa = M["spout"][..., None]
    scol = multi_stop(P["drop"], np.clip((330 - y) / 130.0, 0, 1))
    arr = arr * (1 - sa) + scol * sa
    da = M["drops"][..., None]
    arr = arr * (1 - da) + dcol * da

    # deterministic ±0.5 LSB dither so the smooth gradients don't band (not visible noise)
    rng = np.random.default_rng(7)
    arr = arr + (rng.random((W, W, 1), dtype=np.float32) - 0.5) * 1.0

    img = Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8), "RGB")
    return img, M, fit


# --------------------------------------------------------------------------------------
# validation
# --------------------------------------------------------------------------------------
def _png_header(path: Path):
    """Return (width, height, bit_depth, colour_type) from the PNG IHDR chunk."""
    with open(path, "rb") as fh:
        head = fh.read(33)
    if head[:8] != b"\x89PNG\r\n\x1a\n" or head[12:16] != b"IHDR":
        raise ValueError(f"{path.name}: not a PNG")
    w, h, depth, ctype = struct.unpack(">IIBB", head[16:26])
    return w, h, depth, ctype


def validate(out_dir: Path, contents_checkout: bool = True):
    """Validate the three generated icons + Contents.json. Returns (ok, report lines)."""
    lines, ok = [], True

    def check(cond, msg):
        nonlocal ok
        lines.append(("  OK   " if cond else "  FAIL ") + msg)
        ok = ok and bool(cond)

    for mode, name in MODES:
        p = out_dir / name
        if not p.exists():
            check(False, f"{name}: missing")
            continue
        w, h, depth, ctype = _png_header(p)
        check((w, h) == (W, W), f"{name}: PNG {w}×{h} (expected {W}×{W})")
        check(depth == 8 and ctype == 2, f"{name}: PNG bit depth {depth}, colour type {ctype} (expected 8, 2 = RGB, no alpha)")
        im = Image.open(p)
        check(im.mode == "RGB", f"{name}: Pillow mode {im.mode} (no alpha), size {im.size}")
        check("transparency" not in im.info, f"{name}: no tRNS/transparency chunk")
        arr = np.asarray(im)
        check(arr.shape == (W, W, 3), f"{name}: array shape {arr.shape}")
        lum = (0.2126 * arr[..., 0] + 0.7152 * arr[..., 1] + 0.0722 * arr[..., 2]) / 255.0
        check(lum.max() > 0.85 and lum.min() < 0.1,
              f"{name}: luminance range {lum.min():.2f}–{lum.max():.2f} (bright subject on dark ground)")
        if mode == "tinted":
            check(bool(np.array_equal(arr[..., 0], arr[..., 1]) and np.array_equal(arr[..., 1], arr[..., 2])),
                  f"{name}: neutral grayscale (R=G=B for all pixels)")
        lines.append(f"         sha256 {__import__('hashlib').sha256(p.read_bytes()).hexdigest()[:16]}…  {p.stat().st_size:,} bytes")

    cpath = out_dir / "Contents.json"
    if contents_checkout:
        try:
            cj = json.loads(cpath.read_text())
            imgs = cj["images"]
            check(len(imgs) == 3, f"Contents.json: {len(imgs)} image entries")
            got = {}
            for e in imgs:
                app = (e.get("appearances") or [{}])[0].get("value", "default")
                got[app] = e
            for mode, name, exp in [("light", "AppIcon-1024.png", "default"),
                                    ("dark", "AppIcon-1024-dark.png", "dark"),
                                    ("tinted", "AppIcon-1024-tinted.png", "tinted")]:
                e = next((v for k, v in got.items() if (k == exp)), None)
                if e is None:
                    check(False, f"Contents.json: no '{exp}' appearance entry")
                    continue
                check(e.get("filename") == name and e.get("size") == "1024x1024"
                      and e.get("idiom") == "universal" and e.get("platform") == "ios",
                      f"Contents.json: '{exp}' → {e.get('filename')} ({e.get('size')}, {e.get('platform')})")
                check((out_dir / e["filename"]).exists(), f"Contents.json: '{exp}' file exists on disk")
            check(cj.get("info") == {"author": "xcode", "version": 1}, "Contents.json: info block intact")
        except Exception as exc:  # noqa: BLE001
            check(False, f"Contents.json: parse error: {exc}")
    return ok, lines


# --------------------------------------------------------------------------------------
# CLI
# --------------------------------------------------------------------------------------
def generate(out_dir: Path, preview: Path | None):
    out_dir.mkdir(parents=True, exist_ok=True)
    cached = fit_masks(build_masks())
    _, M, fit = render("light", cached)
    for mode, name in MODES:
        img, _, _ = render(mode, cached)
        img.save(out_dir / name, "PNG", optimize=True)
        print(f"wrote {out_dir / name}  ({img.size[0]}×{img.size[1]} {img.mode}, {(out_dir / name).stat().st_size:,} bytes)")
    if preview is not None:
        preview.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(out_dir / "AppIcon-1024.png", preview)
        print(f"wrote {preview}  (1024 preview of the default icon)")

    # --- subject fit report (from the fitted masks) ---------------------------------------
    full = np.maximum(M["sil"], np.maximum(M["drops"], M["spout"]))
    ys, xs = np.where(full > 0.5)
    x0, x1, y0, y1 = int(xs.min()), int(xs.max()), int(ys.min()), int(ys.max())
    print("\nsubject fit:")
    print(f"  fit scale {fit['scale']:.4f}  design bbox {tuple(round(v, 1) for v in fit['design_bbox'])}")
    print(f"  occupied px x {x0}..{x1}, y {y0}..{y1}  →  margins L{x0} R{W - 1 - x1} T{y0} B{W - 1 - y1}")
    print(f"  subject coverage {full.mean() * 100:.1f}% of canvas (whale silhouette {M['sil'].mean() * 100:.1f}%, "
          f"droplets+spout {np.maximum(M['drops'], M['spout']).mean() * 100:.2f}%)")
    return M


def main(argv=None):
    ap = argparse.ArgumentParser(description="Generate the Aurora Whale AppIcon set (default / dark / tinted).")
    ap.add_argument("--out", type=Path, default=DEFAULT_OUT, help="output .appiconset directory")
    ap.add_argument("--preview", type=Path, default=DEFAULT_PREVIEW,
                    help="path for the 1024 default-icon preview (default: verification/ios-fixes-0.4.13/icon-preview.png)")
    ap.add_argument("--no-preview", action="store_true", help="do not write the preview copy")
    ap.add_argument("--check-only", action="store_true", help="only validate existing output files")
    args = ap.parse_args(argv)

    if not args.check_only:
        generate(args.out, None if args.no_preview else args.preview)

    ok, lines = validate(args.out, contents_checkout=(args.out == DEFAULT_OUT or (args.out / "Contents.json").exists()))
    print("\nvalidation:")
    print("\n".join(lines))
    print("\nRESULT:", "PASS — all icons are 1024×1024 RGB with no alpha; Contents.json valid" if ok else "FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
