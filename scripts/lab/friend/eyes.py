# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Finding words in a picture, for apps or moments without a screen reader tree. A Mac reads with its own Vision framework where that works, all others with tesseract if it is there."""
import csv
import difflib
import functools
import io
import shutil
import subprocess
import sys

from PIL import Image, ImageDraw, ImageFont

SCALE = 2
trouble = []  # Why nothing can be read. It must not stop a friend who can still find things in the tree.


LOOKALIKE = str.maketrans("01i!", "olll", " |[]")


def fold(text):
    """Without what a picture's reader confuses: look-alike letters, and a cursor read as a bar."""
    return (text or "").lower().translate(LOOKALIKE).replace("rn", "m")


def alike(want, seen, least=0.85):
    """Whether one of the read texts is the wanted one, give or take a letter."""
    want = fold(want)
    return any(want in (got := fold(one)) or difflib.SequenceMatcher(None, want, got).ratio() >= least for one in seen)


def lookalikes(want, words, exact=False):
    """The words that are the wanted one but for look-alike letters. No letter more or less: on and off stay apart."""
    want = fold(want)
    return [w for w in words if (want == fold(w["name"]) if exact else want in fold(w["name"]))]


def words(image, box=None, scale=SCALE):
    """Lines of text and their single words, in the same form as screen reader elements. Nothing when pictures cannot be read here."""
    left, top = box[:2] if box else (0, 0)
    try:
        return _read(way_to_read()[0], image.crop(box) if box else image, left, top, scale)
    except Exception as error:  # Apple's own errors come as many kinds.
        trouble[:] = [f"{type(error).__name__}: {error}"[:300]]
        return []


def _read(way, part, left, top, scale=SCALE):
    return _tesseract(part, left, top, scale) if way == "tesseract" else _vision(part, left, top, way)


def _tesseract(part, left, top, scale=SCALE):
    grey = part.convert("L")
    grey = grey.resize((grey.width * scale, grey.height * scale))
    data = io.BytesIO()
    grey.save(data, "PNG", compress_level=1)
    table = subprocess.run(["tesseract", "-", "-", "--psm", "11", "tsv"], input=data.getvalue(), capture_output=True, timeout=60).stdout.decode()
    lines = {}
    for row in csv.DictReader(io.StringIO(table), delimiter="\t", quoting=csv.QUOTE_NONE):
        if (row["text"] or "").strip() and float(row["conf"]) > 30:
            lines.setdefault((row["block_num"], row["par_num"], row["line_num"]), []).append(row)
    found = []
    for row_list in lines.values():
        found.append(_item(row_list, left, top, scale))
        found += [_item([row], left, top, scale) for row in row_list if len(row_list) > 1]
    return found


@functools.cache
def way_to_read():
    """The first way that works on this machine, and what each tried one told: a rented Mac has no real graphics card, so Vision's good way may not work there."""
    test = Image.new("RGB", (1280, 960), "white")
    ImageDraw.Draw(test).text((200, 300), "Username", fill="black", font=ImageFont.load_default(14))
    told, some = {}, None
    for way in ["accurate", "accurate without a card"] * (sys.platform == "darwin") + ["tesseract"] * bool(shutil.which("tesseract")) + ["fast"] * (sys.platform == "darwin"):
        try:
            told[way] = [w["name"] for w in _read(way, test, 0, 0)]
        except Exception as error:
            told[way] = f"{type(error).__name__}: {error}"
            continue
        if "Username" in told[way]:
            return way, told
        some = some or (way if told[way] else None)
    if some:
        return some, told  # It misreads letters, which is still better than nothing.
    raise RuntimeError(f"no words can be read in a picture here, tried {told}")


def _vision(image, dx, dy, way):
    """Lines and their words, as Apple's Vision reads them. It counts from the lower left corner, in shares of the picture."""
    import Vision
    from Foundation import NSData, NSMakeRange
    data = io.BytesIO()
    image.convert("RGB").resize((image.width * SCALE, image.height * SCALE)).save(data, "PNG", compress_level=1)
    raw = data.getvalue()
    asked = Vision.VNRecognizeTextRequest.alloc().init()
    asked.setRecognitionLevel_(Vision.VNRequestTextRecognitionLevelFast if way == "fast" else Vision.VNRequestTextRecognitionLevelAccurate)
    asked.setUsesLanguageCorrection_(False)
    asked.setMinimumTextHeight_(6 / image.height)  # Otherwise small print counts as noise in a large picture.
    if way == "accurate without a card":
        asked.setUsesCPUOnly_(True)
    good, error = Vision.VNImageRequestHandler.alloc().initWithData_options_(NSData.dataWithBytes_length_(raw, len(raw)), None).performRequests_error_([asked], None)
    if not good:
        raise RuntimeError(f"Vision: {error}")
    found = []

    def place(text, box):
        found.append({"role": "text", "name": text, "value": "", "enabled": True, "focused": False, "x": box.origin.x * image.width + dx,
                      "y": (1 - box.origin.y - box.size.height) * image.height + dy, "w": box.size.width * image.width, "h": box.size.height * image.height})

    for seen in asked.results() or []:
        best = seen.topCandidates_(1)[0]
        line = best.string()
        place(line, seen.boundingBox())
        at, words_ = 0, line.split()
        for word in words_ if len(words_) > 1 else []:
            at = line.index(word, at)
            box, _ = best.boundingBoxForRange_error_(NSMakeRange(at, len(word)), None)
            at += len(word)
            if box:
                place(word, box.boundingBox())
    return found


def _item(rows, dx, dy, scale):
    left, top = min(int(r["left"]) for r in rows), min(int(r["top"]) for r in rows)
    right = max(int(r["left"]) + int(r["width"]) for r in rows)
    bottom = max(int(r["top"]) + int(r["height"]) for r in rows)
    return {"role": "text", "name": " ".join(r["text"] for r in rows), "value": "", "enabled": True, "focused": False,
            "x": left / scale + dx, "y": top / scale + dy, "w": (right - left) / scale, "h": (bottom - top) / scale}
