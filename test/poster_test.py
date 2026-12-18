"""Local renderer smoke tests without a provider or user data."""
import io
from pathlib import Path
import subprocess
import sys
from PIL import Image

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
print("poster_test PASS")
