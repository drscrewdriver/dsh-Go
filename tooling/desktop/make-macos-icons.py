#!/usr/bin/env python3
"""Draws the Mac icons from the brand vectors (app/assets/brand).

  app icon  tile.svg on Apple's grid: an 824 pt tile on a 1024 pt canvas, with its shadow
            -> app/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_*.png
  menu bar  glyph-mono.svg as a template image (macOS colours it from the alpha), 18 pt at @2x
            -> app/assets/brand/menu_bar.png

Usage: make-macos-icons.py --browser <Chrome or Edge executable>   (needs Pillow)
"""
import argparse
import pathlib
import subprocess
import tempfile
import time

from PIL import Image

ROOT = pathlib.Path(__file__).resolve().parents[2]
BRAND = ROOT / "app/assets/brand"
ICONS = ROOT / "app/macos/Runner/Assets.xcassets/AppIcon.appiconset"

TILE = (
    "<div style='position:absolute;left:100px;top:100px;width:824px;height:824px;"
    "filter:drop-shadow(0 12px 14px rgba(0,0,0,.30))'>{svg}</div>"
)
GLYPH = "<div style='position:absolute;left:32px;top:32px;width:960px;height:960px;color:#000'>{svg}</div>"


def render(browser: str, body: str) -> Image.Image:
    page = (
        "<!doctype html><style>html,body{margin:0;background:transparent}svg{width:100%;height:100%;display:block}</style>"
        + body
    )
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as work:
        html, png = pathlib.Path(work, "icon.html"), pathlib.Path(work, "icon.png")
        html.write_text(page, encoding="utf-8")
        subprocess.run(
            [
                browser, "--headless", "--disable-gpu", "--hide-scrollbars", "--force-device-scale-factor=1",
                "--default-background-color=00000000", "--window-size=1024,1024",
                f"--user-data-dir={work}/profile", f"--screenshot={png}", html.as_uri(),
            ],
            check=True, capture_output=True, timeout=60,
        )
        # On Windows the browser hands over to another process and returns before it has drawn.
        for _ in range(100):
            try:
                return Image.open(png).convert("RGBA").copy()
            except OSError:
                time.sleep(0.2)
        raise SystemExit("the browser drew nothing")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--browser", required=True)
    args = parser.parse_args()
    tile = render(args.browser, TILE.format(svg=(BRAND / "tile.svg").read_text(encoding="utf-8")))
    for size in (16, 32, 64, 128, 256, 512, 1024):
        tile.resize((size, size), Image.LANCZOS).save(ICONS / f"app_icon_{size}.png", optimize=True)
    glyph = render(args.browser, GLYPH.format(svg=(BRAND / "glyph-mono.svg").read_text(encoding="utf-8")))
    alpha = glyph.resize((36, 36), Image.LANCZOS).getchannel("A")
    menu = Image.new("RGBA", alpha.size, (0, 0, 0, 0))
    menu.putalpha(alpha)
    menu.save(BRAND / "menu_bar.png", optimize=True)


if __name__ == "__main__":
    main()
