#!/usr/bin/env python3
"""Render the checked-in vector mark for Flutter, Android and Windows.
Requires Inkscape and Pillow; generated assets are committed, not generated at build time.
"""
from pathlib import Path
import subprocess
import tempfile
from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
ICONS = ROOT / "app/assets/icons"
RES = ROOT / "app/android/app/src/main/res"
SIZES = (16, 20, 24, 32, 40, 48, 64, 128, 256)
BG = "#181315"

def render_mark():
    with tempfile.TemporaryDirectory() as d:
        png = Path(d) / "mark.png"
        subprocess.run(["inkscape", str(ICONS / "nexvpn_mark.svg"),
                        "--export-type=png", "--export-width=1024",
                        f"--export-filename={png}"], check=True)
        return Image.open(png).convert("RGBA").copy()

def centered(mark, edge, width):
    mark = mark.crop(mark.getbbox())
    mark.thumbnail((int(edge * width), int(edge * width)), Image.Resampling.LANCZOS)
    return mark, ((edge-mark.width)//2, (edge-mark.height)//2)

def app_tile(mark, edge=1024):
    im = Image.new("RGBA", (edge, edge))
    ImageDraw.Draw(im).rounded_rectangle((0, 0, edge-1, edge-1), radius=edge*0.22, fill=BG)
    overlay, pos = centered(mark, edge, 0.81)
    im.alpha_composite(overlay, pos)
    return im

def tray_tile(mark, status):
    edge = 1024
    # Keep immutable full-colour identity; the small status dot is the only state signal.
    im = Image.new("RGBA", (edge, edge))
    ImageDraw.Draw(im).rounded_rectangle((30,30,994,994), radius=220, fill=BG,
                                        outline="#A29A97", width=22)
    overlay, pos = centered(mark, edge, 0.75)
    im.alpha_composite(overlay, (pos[0]-32, pos[1]-42))
    d = ImageDraw.Draw(im)
    d.ellipse((696,696,1004,1004), fill=BG)
    d.ellipse((735,735,966,966), fill=status, outline="#FFFFFF", width=14)
    return im

def ico(im, target):
    im.resize((256,256), Image.Resampling.LANCZOS).save(target, format="ICO",
                sizes=[(s,s) for s in SIZES])

def main():
    mark = render_mark()
    mark.resize((256,256), Image.Resampling.LANCZOS).save(ICONS / "nexvpn_mark.png", optimize=True)
    tile = app_tile(mark)
    ico(tile, ROOT / "app/windows/runner/resources/app_icon.ico")
    for label, color in {"connected":"#2EE59D","connecting":"#FDC525",
                         "disconnected":"#A8A6A6","error":"#F04B36"}.items():
        ico(tray_tile(mark,color), ICONS / f"tray_{label}.ico")
    for density, size in {"mdpi":48,"hdpi":72,"xhdpi":96,"xxhdpi":144,"xxxhdpi":192}.items():
        tile.resize((size,size),Image.Resampling.LANCZOS).save(
            RES / f"mipmap-{density}/ic_launcher.png", optimize=True)
        fg_dir = RES / f"drawable-{density}"
        fg_dir.mkdir(exist_ok=True)
        edge = int(size * 108 / 48)
        fg = Image.new("RGBA",(edge,edge))
        overlay, pos = centered(mark, edge, .55)
        fg.alpha_composite(overlay, pos)
        fg.save(fg_dir / "nexvpn_adaptive_foreground.png", optimize=True)
    splash_dir = RES / "drawable-nodpi"
    splash_dir.mkdir(exist_ok=True)
    mark.resize((288,288),Image.Resampling.LANCZOS).save(splash_dir / "nexvpn_splash.png", optimize=True)

if __name__ == "__main__":
    main()
