"""Read an image on stdin, emit a 600 x 900 JPEG. No network or model calls."""
import io
import os
import sys
from PIL import Image, ImageDraw, ImageFont, ImageOps

Image.MAX_IMAGE_PIXELS = 24000000
FONT = ("C:/Windows/Fonts/msyhbd.ttc" if os.name == "nt" else
        "/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc")


def prepare(source):
    if source.width * source.height > Image.MAX_IMAGE_PIXELS:
        raise ValueError("image too large")
    photo = ImageOps.exif_transpose(source).convert("RGB")
    photo.thumbnail((2000, 2400), Image.Resampling.LANCZOS)
    return photo


class FaceDetectorUnavailable(Exception):
    pass


class MissingPortraitFace(Exception):
    pass


def cascade(name):
    try:
        import cv2
        directory = getattr(getattr(cv2, "data", None), "haarcascades",
                            "/usr/share/opencv4/haarcascades")
        detector = cv2.CascadeClassifier(os.path.join(directory, "haarcascade_" + name + ".xml"))
        if not detector.empty():
            return detector
    except (ImportError, AttributeError):
        pass
    raise FaceDetectorUnavailable(name)


def frontal_faces(photo):
    try:
        detector = cascade("frontalface_default")
    except FaceDetectorUnavailable:
        return None
    import numpy as np
    gray = np.array(photo.convert("L"))
    faces = detector.detectMultiScale(gray, 1.1, 6, minSize=(36, 36))
    return sorted((tuple(map(int, face)) for face in faces),
                  key=lambda r: r[2] * r[3], reverse=True)


def eye_pair(eyes):
    # Coordinates are normalized to a 160 x 160 face. A neckline or a
    # garment pattern can pass the frontal cascade on its own.
    centers = [(x + w / 2, y + h / 2) for x, y, w, h in eyes]
    return any(18 <= lx <= 72 and 88 <= rx <= 142 and 36 <= rx - lx <= 100
               and 30 <= ly <= 88 and 30 <= ry <= 88 and abs(ly - ry) <= 26
               for lx, ly in centers for rx, ry in centers)


def generated_face(photo):
    detector = cascade("frontalface_default")
    eyes = cascade("eye")
    import cv2
    import numpy as np
    # Work at poster scale, but crop from the best available source.
    scale = min(1200 / photo.width, 900 / photo.height)
    size = (max(1, round(photo.width * scale)), max(1, round(photo.height * scale)))
    gray = np.array(photo.convert("L").resize(size, Image.Resampling.LANCZOS))
    for view in (gray, cv2.equalizeHist(gray)):
        faces = detector.detectMultiScale(view, 1.06, 4, minSize=(48, 48))
        for x, y, w, h in sorted(faces, key=lambda r: -int(r[2])):
            if y < .15 * h or y + h / 2 > .6 * size[1]:
                continue
            patch = cv2.resize(view[y:y+h, x:x+w], (160, 160))[:104]
            hits = eyes.detectMultiScale(patch, 1.08, 4, minSize=(16, 16), maxSize=(58, 58))
            if eye_pair(hits):
                return tuple(round(float(v) / scale) for v in (x, y, w, h))
    raise MissingPortraitFace()


def portrait_score(photo, faces):
    """101–200 half-length, 1–100 wider shot, 0 headshot.
    -1 is invalid or ambiguous, -2 is an unclassified reference only.
    """
    if faces is not None and len(faces) > 1 and faces[1][2] >= faces[0][2] * .55:
        return -1
    if not faces:
        return -2
    x, y, w, h = faces[0]
    # Check the available framing in a 2:3 crop, not the uncropped height.
    # Reject close-ups even when tagged as a professional photo shoot.
    room = min(photo.height - y, photo.width * 1.5 - .4 * h) / h
    if room < 3.15:
        return 0
    if min(photo.size) < 300 or photo.height < 450 or h < 64:
        return -2
    import statistics
    from PIL import ImageFilter
    patch = photo.crop((x, y, x + w, y + h)).convert("L").resize((96, 96))
    edges = patch.filter(ImageFilter.FIND_EDGES).crop((2, 2, 94, 94))
    contrast = statistics.pstdev(edges.tobytes())
    if contrast < 5:
        return -2
    framing = max(0, 30 - abs(photo.height / h - 4.6) * 6)
    tier = 100 if room < 5.7 else 0
    return tier + round(10 + framing + min(contrast, 25) + min(h / 6, 35))


def inspect(data):
    try:
        source = Image.open(io.BytesIO(data), formats=("JPEG", "PNG", "WEBP"))
        photo = prepare(source)
    except (ValueError, OSError, Image.DecompressionBombError):
        return -1
    return portrait_score(photo, frontal_faces(photo))


def portrait(source, *, creative=False):
    photo = prepare(source)
    if creative:
        face = generated_face(photo)
    else:
        faces = frontal_faces(photo)
        face = faces[0] if faces else None
    crop_h = min(photo.height, photo.width * 1.5)
    if face is not None:
        x, y, w, h = face
        # Generated images are already composed. Never zoom them again.
        if not creative:
            crop_h = min(crop_h, 4.5 * h)
        focus_x, focus_y = x + w / 2, y + h / 2
        top = focus_y - .265 * crop_h
        if creative:
            top = min(top, y - .5 * h)
    else:
        focus_x = photo.width / 2
        top = (photo.height - crop_h) * .18
    crop_w = crop_h * 2 / 3
    left = max(0, min(photo.width - crop_w, focus_x - crop_w * .54))
    top = max(0, min(photo.height - crop_h, top))
    if creative and (left > x or top > y or left + crop_w < x + w or top + crop_h < y + h):
        raise MissingPortraitFace()
    # Crop before scaling to avoid allocating a full zoomed image.
    box = (left, top, min(photo.width, left + crop_w), min(photo.height, top + crop_h))
    out = photo.resize((600, 900), Image.Resampling.LANCZOS, box=box)
    offset = 28
    if face is not None and (x - left) * 900 / crop_h < 126:
        offset = max(28, min(650, round((y + h - top) * 900 / crop_h + 16)))
    return out, offset


def compose(data, name, roman, *, creative=False):
    source = Image.open(io.BytesIO(data), formats=("JPEG", "PNG", "WEBP"))
    out, offset = portrait(source, creative=creative)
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


def brand_poster(data, name, original):
    """2:3 black brand card. Preserve the mark's aspect ratio and alpha."""
    import hashlib
    import math
    from PIL import ImageColor
    name = " ".join(name.split())[:200]
    original = " ".join(original.split())[:200]
    seed = hashlib.sha256(name.encode("utf-8")).digest()
    accent, shadow = [
        ("#f4c866", "#895120"), ("#dadfec", "#626679"),
        ("#fa6552", "#a61621"), ("#88ddf1", "#246486"),
    ][seed[0] % 4]
    out = Image.new("RGB", (600, 900), "#030305")
    if data:
        source = Image.open(io.BytesIO(data), formats=("JPEG", "PNG", "WEBP"))
        if source.width * source.height > Image.MAX_IMAGE_PIXELS:
            raise ValueError("image too large")
        mark = ImageOps.exif_transpose(source).convert("RGBA")
        # The official SODSTAR announcement shows the old and new marks
        # side-by-side. Only this exact asset uses the right-hand lockup.
        if name.casefold() == "sodstar" and hashlib.sha256(data).hexdigest() == (
                "0a4fc57c9b6e3b28a5b04187907408ec7f9a32b4af80a25a727a905605714a61"):
            mark = mark.crop((736, 181, 926, 346))
        bounds = mark.getbbox()
        if not bounds:
            raise ValueError("empty logo")
        mark = mark.crop(bounds)
        if min(mark.size) < 8 or max(mark.size) < 48:
            raise ValueError("placeholder image")
        mark = ImageOps.contain(mark, (510, 420), Image.Resampling.LANCZOS)
        # Dark ink on transparent pixels needs a light background. Ignore
        # hidden RGB in transparent margins when measuring the ink.
        luminance = ImageOps.grayscale(mark)
        hist = luminance.histogram(mask=mark.getchannel("A").point(lambda a: 255 if a > 100 else 0))
        if sum(hist[:85]) > sum(hist) * .35:
            draw = ImageDraw.Draw(out)
            draw.rounded_rectangle((25, 320-mark.height//2-32, 575, 320+mark.height//2+32),
                                   radius=18, fill="#f5f1e7")
        out.paste(mark, ((600-mark.width)//2, 320-mark.height//2), mark)
    else:
        # An original full-name design. No simulated initial or borrowed
        # parent mark when the label has no identifiable graphic.
        ink = ImageColor.getrgb(accent)
        dark = ImageColor.getrgb(shadow)
        draw = ImageDraw.Draw(out)
        for y in range(900):
            strength = .18 * math.exp(-((y-455)/275)**2)
            draw.line((0, y, 599, y), fill=tuple(4+round(c*strength) for c in dark))
        for i in range(11):
            offset = (i-5)*12
            tone = tuple(round(c * (.38-abs(i-5)*.055)) for c in ink)
            box = (60+offset, 132+offset, 540-offset, 768-offset)
            if seed[1] % 2:
                draw.ellipse(box, outline=tone, width=2)
            else:
                draw.rounded_rectangle(box, radius=75+offset, outline=tone, width=2)
        for y in (240, 660):
            for x, r in [(261, 5), (300, 14), (339, 5)]:
                draw.polygon([(x, y-r), (x+r, y), (x, y+r), (x-r, y)], fill=accent)

    draw = ImageDraw.Draw(out)
    def label(text, y, size, color, max_height):
        font = ImageFont.truetype(FONT, size, index=0 if os.name == "nt" else 2)
        lines = [text]
        if font.getlength(text) > 760 and len(text) > 6 and (data or len(text) > 10 or ' ' in text):
            mid = len(text)//2
            gaps = [i for i,v in enumerate(text) if v.isspace() and mid*.5 < i < mid*1.5]
            cut = min(gaps, key=lambda i: abs(i-mid)) if gaps else mid
            lines = [text[:cut].strip(), text[cut:].strip()]
        value = "\n".join(lines)
        x0,y0,x1,y1 = draw.multiline_textbbox((0,0), value, font=font, align="center")
        tile = Image.new("RGBA", (max(1, math.ceil(x1-x0+4)), max(1, math.ceil(y1-y0+4))))
        ImageDraw.Draw(tile).multiline_text((2-x0,2-y0), value, fill=color, font=font, align="center")
        tile.thumbnail((534,max_height),Image.Resampling.LANCZOS)
        out.paste(tile, ((600-tile.width)//2,y-tile.height//2),tile)
    if not data:
        bilingual = original and original.casefold() != name.casefold()
        label(name, 410 if bilingual else 450, 128, "#fff9ea", 220 if bilingual else 300)
        if bilingual:
            label(original, 568, 40, accent, 75)
        return out
    label(name, 641, 85, "#fff9ea", 154)
    draw.line((100,749,500,749), fill=accent, width=2)
    if original and original.casefold() != name.casefold():
        label(original, 802, 32, accent, 76)
    return out


if __name__ == "__main__":
    data = sys.stdin.buffer.read()
    if len(sys.argv) == 4 and sys.argv[1] == "--brand":
        brand_poster(data, *sys.argv[2:4]).save(sys.stdout.buffer, "JPEG", quality=95)
    elif len(sys.argv) == 4 and sys.argv[1] == "--creative":
        try:
            compose(data, *sys.argv[2:4], creative=True).save(sys.stdout.buffer, "JPEG", quality=94)
        except MissingPortraitFace:
            sys.exit(20)
        except FaceDetectorUnavailable:
            sys.exit(21)
    elif sys.argv[1:] == ["--inspect"]:
        print(inspect(data))
    else:
        compose(data, *sys.argv[1:3]).save(sys.stdout.buffer, "JPEG", quality=94)
