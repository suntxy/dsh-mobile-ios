#!/usr/bin/env python3
"""Terminal Prompt — AppIcon generator for dsh mobile terminal.

The art is an original "Terminal Prompt · Warm Sand" icon: a dark terminal
window with a cream command prompt chevron and an amber cursor on a warm
sand background. It contains no third-party logos or trademark artwork.

Source SVGs (all 1024×1024, self-contained, no fonts or external images):

* tools/app-icon/AppIcon-light.svg   — default warm sand appearance
* tools/app-icon/AppIcon-dark.svg    — dark appearance (deep pine, cream window)
* tools/app-icon/AppIcon-tinted.svg  — iOS 18 tinted appearance (neutral grayscale)

Outputs (all 1024×1024, RGB, opaque, colour type 2 — no alpha channel):

* DshMobile/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png
* DshMobile/Assets.xcassets/AppIcon.appiconset/AppIcon-1024-dark.png
* DshMobile/Assets.xcassets/AppIcon.appiconset/AppIcon-1024-tinted.png
* docs/screenshots/05-app-icon.png — rounded RGBA preview of the default icon

Usage:
    python3 ios/tools/make_app_icon.py
    python3 ios/tools/make_app_icon.py --check-only
    python3 ios/tools/make_app_icon.py --out DIR [--preview PATH | --no-preview]

Requirements: Pillow for validation/preview; local Chrome or Chromium for SVG
rasterization (override with --chrome or CHROME_BIN). The generated PNGs are
committed, so Xcode builds do not need this script or Chrome.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

from PIL import Image, ImageDraw

W = H = 1024
HERE = Path(__file__).resolve().parent
IOS_DIR = HERE.parent
DEFAULT_OUT = IOS_DIR / "DshMobile" / "Assets.xcassets" / "AppIcon.appiconset"
DEFAULT_PREVIEW = IOS_DIR / "docs" / "screenshots" / "05-app-icon.png"
SOURCE_DIR = HERE / "app-icon"

MODES = [
    ("light", "AppIcon-light.svg", "AppIcon-1024.png"),
    ("dark", "AppIcon-dark.svg", "AppIcon-1024-dark.png"),
    ("tinted", "AppIcon-tinted.svg", "AppIcon-1024-tinted.png"),
]
EXPECTED_APPEARANCES = {"light": "default", "dark": "dark", "tinted": "tinted"}


def png_header(path: Path):
    """Return (width, height, bit depth, colour type) from the PNG IHDR chunk."""
    with open(path, "rb") as fh:
        head = fh.read(33)
    if head[:8] != b"\x89PNG\r\n\x1a\n" or head[12:16] != b"IHDR":
        raise ValueError(f"{path.name}: not a PNG")
    return struct.unpack(">IIBB", head[16:26])


def find_chrome(explicit: str | None) -> str:
    candidates = [explicit, os.environ.get("CHROME_BIN")]
    candidates += [
        "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
        "/Applications/Chromium.app/Contents/MacOS/Chromium",
        shutil.which("google-chrome"),
        shutil.which("google-chrome-stable"),
        shutil.which("chromium"),
        shutil.which("chromium-browser"),
        shutil.which("microsoft-edge"),
    ]
    for candidate in candidates:
        if candidate and Path(candidate).is_file():
            return str(candidate)
    raise SystemExit(
        "未找到 Chrome / Chromium。请安装 Chrome，或用 --chrome / 环境变量 CHROME_BIN 指定可执行文件。"
    )


def rasterize_svg(svg: Path, dest: Path, chrome_bin: str) -> None:
    """Render one square SVG to a 1024×1024 PNG screenshot via headless Chrome."""
    with tempfile.TemporaryDirectory(prefix="dsh-app-icon-") as tmp:
        profile = Path(tmp) / "profile"
        profile.mkdir()
        cmd = [
            chrome_bin,
            "--headless=new",
            "--disable-gpu",
            "--hide-scrollbars",
            "--no-sandbox",
            "--disable-dev-shm-usage",
            "--allow-file-access-from-files",
            "--user-data-dir=" + str(profile),
            "--force-device-scale-factor=1",
            "--window-size=1024,1024",
            "--virtual-time-budget=1800",
            "--screenshot=" + str(dest),
            svg.resolve().as_uri(),
        ]
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=120)
        if not dest.exists() or dest.stat().st_size == 0:
            tail = (proc.stderr or proc.stdout)[-1000:]
            raise RuntimeError(f"Chrome 渲染 {svg.name} 失败（exit {proc.returncode}）：{tail}")


def make_preview(source: Path, dest: Path) -> None:
    """Write a 1024 RGBA rounded preview for the README hero image."""
    im = Image.open(source).convert("RGB")
    scale = 4
    mask = Image.new("L", (W * scale, H * scale), 0)
    ImageDraw.Draw(mask).rounded_rectangle(
        (0, 0, W * scale - 1, H * scale - 1), radius=int(W * scale * 0.224), fill=255
    )
    mask = mask.resize((W, H), Image.LANCZOS)
    out = im.convert("RGBA")
    out.putalpha(mask)
    dest.parent.mkdir(parents=True, exist_ok=True)
    out.save(dest, "PNG", optimize=True)


def generate(out_dir: Path, preview: Path | None, chrome_bin: str) -> None:
    out_dir.mkdir(parents=True, exist_ok=True)
    for mode, svg_name, _ in MODES:
        svg = SOURCE_DIR / svg_name
        if not svg.is_file():
            raise SystemExit(f"缺少图标源稿：{svg}")
    with tempfile.TemporaryDirectory(prefix="dsh-app-icon-build-") as tmp:
        tmpdir = Path(tmp)
        rendered: dict[str, Path] = {}
        for mode, svg_name, png_name in MODES:
            raw = tmpdir / (png_name + ".raw.png")
            final = tmpdir / png_name
            rasterize_svg(SOURCE_DIR / svg_name, raw, chrome_bin)
            im = Image.open(raw)
            if im.size != (W, H):
                raise RuntimeError(f"{svg_name} 渲染尺寸异常：{im.size}")
            # The system tinted appearance expects a neutral luminance map.
            if mode == "tinted":
                im = im.convert("L").convert("RGB")
            else:
                im = im.convert("RGB")
            im.save(final, "PNG", optimize=True)
            rendered[mode] = final
        # Only replace committed assets once every render has succeeded.
        for mode, _, png_name in MODES:
            shutil.copyfile(rendered[mode], out_dir / png_name)
        if preview is not None:
            make_preview(rendered["light"], preview)
            print(f"wrote {preview}")
    for _, _, png_name in MODES:
        print(f"wrote {out_dir / png_name}")


def validate(out_dir: Path, preview: Path | None) -> tuple[bool, list[str]]:
    lines: list[str] = []
    ok = True

    def check(cond: bool, message: str) -> None:
        nonlocal ok
        ok = ok and bool(cond)
        lines.append(("  OK   " if cond else "  FAIL ") + message)

    for mode, _, png_name in MODES:
        path = out_dir / png_name
        if not path.exists():
            check(False, f"{png_name}: missing")
            continue
        width, height, depth, ctype = png_header(path)
        check((width, height) == (W, H), f"{png_name}: PNG {width}×{height}")
        check(depth == 8 and ctype == 2, f"{png_name}: depth {depth}, colour type {ctype} (RGB, no alpha)")
        im = Image.open(path)
        check(im.mode == "RGB" and im.size == (W, H), f"{png_name}: Pillow {im.mode} {im.size}")
        check("transparency" not in im.info, f"{png_name}: no tRNS/transparency")
        if mode == "tinted":
            rgb = im.convert("RGB")
            check(
                rgb.getchannel("R").tobytes() == rgb.getchannel("G").tobytes() == rgb.getchannel("B").tobytes(),
                f"{png_name}: neutral grayscale (R=G=B)",
            )
        digest = hashlib.sha256(path.read_bytes()).hexdigest()[:16]
        lines.append(f"         sha256 {digest}…  {path.stat().st_size:,} bytes")

    # Distinct files for the three appearances
    hashes = {hashlib.sha256((out_dir / png).read_bytes()).hexdigest() for _, _, png in MODES if (out_dir / png).exists()}
    check(len(hashes) == len(MODES), "three appearance PNGs are distinct")
    cpath = out_dir / "Contents.json"
    try:
        data = json.loads(cpath.read_text())
        images = data["images"]
        check(len(images) == 3, "Contents.json: 3 image entries")
        for mode, _, png_name in MODES:
            entry = next(
                (item for item in images if item.get("filename") == png_name),
                None,
            )
            check(entry is not None, f"Contents.json: {png_name} entry")
            if entry is None:
                continue
            appearance = next(
                (a.get("value") for a in entry.get("appearances", []) if a.get("appearance") == "luminosity"),
                "default",
            )
            check(appearance == EXPECTED_APPEARANCES[mode], f"Contents.json: {png_name} → {appearance}")
            check(
                entry.get("size") == "1024x1024" and entry.get("idiom") == "universal" and entry.get("platform") == "ios",
                f"Contents.json: {png_name} is universal iOS 1024×1024",
            )
        check(data.get("info") == {"author": "xcode", "version": 1}, "Contents.json: info block intact")
    except Exception as exc:  # noqa: BLE001
        check(False, f"Contents.json: parse error: {exc}")

    if preview is not None:
        if not preview.exists():
            check(False, f"preview missing: {preview}")
        else:
            pv = Image.open(preview)
            check(pv.size == (W, H) and pv.mode == "RGBA", f"preview: RGBA 1024×1024 ({pv.mode})")
            check(pv.getpixel((0, 0))[3] == 0 and pv.getpixel((W // 2, H // 2))[3] == 255, "preview: rounded transparent corners")
            lines.append(f"         preview {preview.relative_to(IOS_DIR) if preview.is_relative_to(IOS_DIR) else preview}")
    return ok, lines


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="Generate / validate the Terminal Prompt AppIcon set.")
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT, help="output AppIcon.appiconset directory")
    parser.add_argument("--preview", type=Path, default=DEFAULT_PREVIEW, help="rounded preview path (README hero)")
    parser.add_argument("--no-preview", action="store_true", help="do not write the preview")
    parser.add_argument("--check-only", action="store_true", help="validate existing outputs without rendering")
    parser.add_argument("--chrome", help="path to Chrome / Chromium binary (default: auto-detect or CHROME_BIN)")
    args = parser.parse_args(argv)
    preview = None if args.no_preview else args.preview
    if not args.check_only:
        generate(args.out, preview, find_chrome(args.chrome))
    ok, lines = validate(args.out, preview)
    print("\nvalidation:")
    print("\n".join(lines))
    print("\nRESULT:", "PASS — AppIcon set is valid" if ok else "FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
