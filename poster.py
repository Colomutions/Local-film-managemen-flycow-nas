"""Read an image on stdin, emit a 600 x 900 JPEG. No network or model calls."""
import io
import os
import sys
from PIL import Image, ImageDraw, ImageFont, ImageOps

Image.MAX_IMAGE_PIXELS = 24000000
FONT = ("C:/Windows/Fonts/msyhbd.ttc" if os.name == "nt" else
        "/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc")


def portrait(source):
    photo = ImageOps.exif_transpose(source).convert("RGB")
    photo.thumbnail((2000, 2400), Image.Resampling.LANCZOS)
    focus = (0.5, 0.33)
    face = None
    try:
        import cv2
        import numpy as np
        cascade_dir = getattr(getattr(cv2, "data", None), "haarcascades",
                              "/usr/share/opencv4/haarcascades")
        detector = cv2.CascadeClassifier(os.path.join(
            cascade_dir, "haarcascade_frontalface_default.xml"))
        if not detector.empty():
            faces = detector.detectMultiScale(np.array(photo.convert("L")), 1.15, 5)
            if len(faces):
                x, y, w, h = max(faces, key=lambda r: r[2] * r[3])
                face = (x, y, w, h)
                focus = ((x + w / 2) / photo.width, (y + h / 2) / photo.height)
    except (ImportError, AttributeError):
        # Some minimal OpenCV distributions omit objdetect. Center crop
        # and fixed margins still work with Pillow alone.
        pass
    scale = max(600 / photo.width, 900 / photo.height)
    photo = photo.resize((round(photo.width * scale), round(photo.height * scale)), Image.Resampling.LANCZOS)
    left = max(0, min(photo.width - 600, round(photo.width * focus[0] - 320)))
    top = max(0, min(photo.height - 900, round(photo.height * focus[1] - 300)))
    offset = 28
    if face is not None and face[0] * scale - left < 126:
        offset = min(650, round((face[1] + face[3]) * scale - top + 16))
    return photo.crop((left, top, left + 600, top + 900)), offset


def compose(data, name, roman):
    source = Image.open(io.BytesIO(data), formats=("JPEG", "PNG", "WEBP"))
    if source.width * source.height > Image.MAX_IMAGE_PIXELS:
        raise ValueError("image too large")
    out, offset = portrait(source)
    name = "".join(name.split())[:32]
    step = min(62, (874 - offset) // max(1, len(name)))
    face = ImageFont.truetype(FONT, max(6, int(step * .83)), index=0 if os.name == "nt" else 2)
    draw = ImageDraw.Draw(out)
    for i, char in enumerate(name):
        draw.text((52, offset + step * i), char, font=face, anchor="mt", fill="#fffaf0",
                  stroke_width=2, stroke_fill="#342529")
    if roman.strip():
        small = ImageFont.truetype(FONT, 17)
        label = Image.new("RGBA", (int(small.getlength(roman[:120])) + 8, 30))
        ImageDraw.Draw(label).text((3, 1), roman[:120], font=small, fill="white",
                                   stroke_width=1, stroke_fill="#342529")
        label.thumbnail((874 - offset, 30))
        label = label.transpose(Image.Transpose.ROTATE_270)
        out.paste(label, (80, offset), label)
    return out


if __name__ == "__main__":
    compose(sys.stdin.buffer.read(), *sys.argv[1:3]).save(sys.stdout.buffer, "JPEG", quality=94)
