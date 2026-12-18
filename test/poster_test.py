"""Local renderer smoke tests without a provider or user data."""
import io
from pathlib import Path
import subprocess
import sys
from unittest.mock import patch
from PIL import Image, ImageDraw

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import poster


# A deterministic stand-in for the detector lets Pillow-only builds verify
# the framing and ranking logic using synthetic pixels, without real faces.
canvas = Image.new("RGB", (1000, 1500), "white")
draw = ImageDraw.Draw(canvas)
face = (560, 200, 180, 180)
draw.rectangle((560, 200, 740, 380), fill="red")
for x in range(560, 740, 12):
    draw.line((x, 200, x, 380), fill="black", width=2)
draw.rectangle((300, 410, 890, 640), fill="green")
draw.rectangle((300, 1100, 890, 1499), fill="blue")
wide = poster.portrait_score(canvas, [face])
half = poster.portrait_score(canvas.crop((0, 0, 1000, 970)), [face])
assert 0 < wide <= 100 < half
assert poster.portrait_score(canvas, []) < 0
assert poster.portrait_score(canvas, None) < 0
assert poster.portrait_score(canvas, [(40, 80, 500, 500)]) == 0
assert poster.portrait_score(canvas.crop((0, 0, 380, 1400)), [face]) == 0
assert poster.portrait_score(canvas, [(300, 120, 600, 600)]) == 0
assert poster.portrait_score(canvas, [face, (70, 80, 170, 170)]) < 0
assert poster.inspect(b"bad") < 0
with patch.object(poster, "frontal_faces", return_value=[face]):
    crop, offset = poster.portrait(canvas)
    assert crop.size == (600, 900) and offset == 28
    assert crop.getpixel((320, 230))[0] > 180
    assert crop.getpixel((320, 475))[1] > 95
    assert crop.getpixel((320, 880)) == (255, 255, 255)
    assert crop.getpixel((320, 35)) == (255, 255, 255)


for size, fmt in [((1580, 800), "JPEG"), ((1024, 1536), "PNG"), ((300, 900), "WEBP")]:
    source = io.BytesIO()
    base = Image.new("RGB", size, "#123456")
    base.save(source, format=fmt)
    data = subprocess.check_output(
        [sys.executable, str(Path(__file__).resolve().parents[1] / "poster.py"),
         "测试姓名", "Test Name"], input=source.getvalue())
    out = Image.open(io.BytesIO(data))
    assert out.size == (600, 900) and out.format == "JPEG"
    # Name and romanization must both be visible, the center remains clear.
    assert out.crop((16, 20, 78, 270)).getextrema()[0][1] > 220
    assert out.crop((81, 20, 110, 200)).getextrema()[0][1] > 190
    assert out.crop((140, 0, 600, 900)).getextrema()[0][1] < 50
# A transparent logo should keep its proportions and the card background.
mark = Image.new("RGBA", (220, 140))
ImageDraw.Draw(mark).ellipse((10, 10, 210, 130), fill="#ec3644")
source = io.BytesIO()
mark.save(source, "PNG")
card = poster.brand_poster(source.getvalue(), "ALPHA", "アルファ")
assert card.size == (600, 900) and card.getpixel((300, 320))[0] > 220
assert card.getpixel((60, 180))[0] < 20 and card.getpixel((300, 150))[0] < 20
assert card.crop((10, 570, 590, 700)).getextrema()[0][1] > 230
for name in ["ALPHA STAR", "星映制作株式会社", "长厂牌名称" * 40]:
    fallback = poster.brand_poster(b"", name, "")
    assert fallback.size == (600, 900)
    assert max(c[1] for c in fallback.crop((70, 100, 530, 530)).getextrema()) > 180
    assert fallback.crop((10, 330, 590, 570)).getextrema()[0][1] > 220
print("poster_test PASS")
