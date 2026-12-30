# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Finding words in a picture, for apps or moments without a screen reader tree. A Mac reads with its own Vision framework, others with tesseract if it is there."""
import csv
import functools
import io
import shutil
import subprocess
import sys

from PIL import Image, ImageDraw, ImageFont

SCALE = 2


def words(image, box=None):
    """Lines of text and their single words, in the same form as screen reader elements."""
    left, top = box[:2] if box else (0, 0)
    part = image.crop(box) if box else image
    if sys.platform == "darwin":
        return _vision(part, left, top, way_to_read())
    if not shutil.which("tesseract"):
        return []
    grey = part.convert("L")
    grey = grey.resize((grey.width * SCALE, grey.height * SCALE))
    data = io.BytesIO()
    grey.save(data, "PNG", compress_level=1)
    table = subprocess.run(["tesseract", "-", "-", "--psm", "11", "tsv"], input=data.getvalue(), capture_output=True, timeout=60).stdout.decode()
    lines = {}
    for row in csv.DictReader(io.StringIO(table), delimiter="\t", quoting=csv.QUOTE_NONE):
        if (row["text"] or "").strip() and float(row["conf"]) > 30:
            lines.setdefault((row["block_num"], row["par_num"], row["line_num"]), []).append(row)
    found = []
    for row_list in lines.values():
        found.append(_item(row_list, left, top))
        found += [_item([row], left, top) for row in row_list if len(row_list) > 1]
    return found


@functools.cache
def way_to_read():
    """Which of Vision's ways works on this machine: a rented Mac has no real graphics card, and a way that does not work there may just tell nothing."""
    test = Image.new("RGB", (1280, 960), "white")
    ImageDraw.Draw(test).text((200, 300), "Username", fill="black", font=ImageFont.load_default(14))
    told = []
    for way in ("accurate", "accurate without a card", "fast"):
        try:
            read = [w["name"] for w in _vision(test, 0, 0, way)]
        except Exception as error:  # Apple's own errors come as many kinds.
            read = f"{type(error).__name__}: {error}"
        told.append(f"{way}: {read}")
        if "Username" in read:
            return way
    raise RuntimeError(f"no words can be read in a picture on this Mac, tried {told}")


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


def _item(rows, dx, dy):
    left, top = min(int(r["left"]) for r in rows), min(int(r["top"]) for r in rows)
    right = max(int(r["left"]) + int(r["width"]) for r in rows)
    bottom = max(int(r["top"]) + int(r["height"]) for r in rows)
    return {"role": "text", "name": " ".join(r["text"] for r in rows), "value": "", "enabled": True, "focused": False,
            "x": left / SCALE + dx, "y": top / SCALE + dy, "w": (right - left) / SCALE, "h": (bottom - top) / SCALE}
