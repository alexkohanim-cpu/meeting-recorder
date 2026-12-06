"""Draw the Meeting Recorder icon: a microphone between sound bars. Writes icon-1024.png (full
square: iPad, Windows, Linux) and icon-macos-1024.png (rounded tile with margin, as macOS expects).

    python3 icon/make_icon.py
"""
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

HERE = Path(__file__).resolve().parent
S = 4096  # drawn at 4x, then scaled down for smooth edges
TOP, BOTTOM = (36, 104, 184), (11, 50, 99)
WHITE, TEAL = (255, 255, 255), (79, 209, 197)


def artwork(size=S):
    img = Image.new("RGB", (size, size))
    px = ImageDraw.Draw(img)
    for y in range(size):
        f = y / (size - 1)
        px.line([(0, y), (size, y)], fill=tuple(round(a + (b - a) * f) for a, b in zip(TOP, BOTTOM)))
    d = ImageDraw.Draw(img)
    u = size / 1024
    cx = size / 2
    # sound bars, mirrored either side of the microphone
    bars = [(235, 150), (300, 280), (365, 160)]
    w = 38 * u
    for dist, height in bars:
        for x in (cx - dist * u, cx + dist * u):
            h = height * u
            d.rounded_rectangle([x - w / 2, 470 * u - h / 2, x + w / 2, 470 * u + h / 2], radius=w / 2, fill=TEAL)
    # microphone head
    mw, top, bottom = 190 * u, 250 * u, 590 * u
    d.rounded_rectangle([cx - mw / 2, top, cx + mw / 2, bottom], radius=mw / 2, fill=WHITE)
    # grille lines
    for k in range(3):
        y = (330 + k * 55) * u
        d.line([(cx - mw / 2 + 40 * u, y), (cx + mw / 2 - 40 * u, y)], fill=(36, 104, 184), width=round(14 * u))
    # holder: a U around the lower half, then the stand and base
    t = round(34 * u)
    r = 165 * u
    cy = 460 * u
    d.arc([cx - r, cy - r, cx + r, cy + r], start=0, end=180, fill=WHITE, width=t)
    for x in (cx - r + t / 2, cx + r - t / 2):  # round the ends of the holder's arms
        d.ellipse([x - t / 2, cy - t / 2, x + t / 2, cy + t / 2], fill=WHITE)
    d.line([(cx, 625 * u), (cx, 740 * u)], fill=WHITE, width=t)
    d.rounded_rectangle([cx - 110 * u, 735 * u, cx + 110 * u, 735 * u + t], radius=t / 2, fill=WHITE)
    return img


def main():
    art = artwork()
    art.resize((1024, 1024), Image.LANCZOS).save(HERE / "icon-1024.png")
    # macOS: an 824 px rounded tile centred on a transparent 1024 canvas, with a soft shadow
    tile = 824 * 4
    mask = Image.new("L", (tile, tile), 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, tile - 1, tile - 1], radius=round(tile * 0.225), fill=255)
    canvas = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    off = (S - tile) // 2
    shadow.paste((0, 0, 0, 90), (off, off + 40, off + tile, off + tile + 40), mask)
    canvas = Image.alpha_composite(canvas, shadow.filter(ImageFilter.GaussianBlur(60)))
    canvas.paste(art.resize((tile, tile), Image.LANCZOS), (off, off), mask)
    canvas.resize((1024, 1024), Image.LANCZOS).save(HERE / "icon-macos-1024.png")
    print("wrote", HERE / "icon-1024.png", HERE / "icon-macos-1024.png")


if __name__ == "__main__":
    main()
