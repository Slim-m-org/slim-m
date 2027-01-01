# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""What a Mac tells a screen reader, in the form that all friends use."""
import eyes

ROLES = {"AXButton": "button", "AXPopUpButton": "button", "AXMenuButton": "button", "AXMenuItem": "button", "AXRadioButton": "radio", "AXCheckBox": "checkbox", "AXTextField": "field", "AXTextArea": "field",
         "AXStaticText": "text", "AXHeading": "heading", "AXImage": "img", "AXSlider": "slider", "AXLink": "link", "AXGroup": "group"}
FRAME = {"AXCloseButton": "close the window", "AXMinimizeButton": "minimise the window", "AXFullScreenButton": "full screen", "AXZoomButton": "full screen"}  # The system's own three.
MOST = 4000


def item(facts, focused=False):
    """One element. Words of plain text stand in the value on a Mac, names of all else in the title or the description."""
    place, size = facts.get("AXPosition"), facts.get("AXSize")
    if not place or not size:
        return None
    raw = facts.get("AXRole") or ""
    role = "switch" if facts.get("AXSubrole") == "AXSwitch" else ROLES.get(raw, raw.removeprefix("AX").lower())
    value = facts.get("AXValue")
    name = facts.get("AXTitle") or facts.get("AXDescription") or FRAME.get(facts.get("AXSubrole"), "")
    if role in ("text", "heading") and not name:
        name, value = value, None
    checked = ""
    if role in ("switch", "checkbox", "radio") and value is not None:
        checked, value = "true" if str(value) in ("1", "True") else "false", None
    elif facts.get("AXSelected") is True:
        checked = "true"
    return {"role": role, "name": str(name or ""), "value": "" if value is None or facts.get("AXSubrole") == "AXSecureTextField" else str(value), "x": place[0], "y": place[1], "w": size[0], "h": size[1],
            "enabled": facts.get("AXEnabled") is not False, "focused": focused, "checked": checked}


def walk(roots, attributes, is_focused, every=False):
    """All elements under `roots` in the order in which they are read. `attributes` asks one element for its facts."""
    found, stack = [], [(root, 0) for root in reversed(roots)]
    while stack and len(found) < MOST:
        element, depth = stack.pop()
        facts = attributes(element)
        if not facts:
            continue  # Went away while being read.
        stack += [(child, depth + 1) for child in reversed(facts.get("AXChildren") or [])]
        one = item(facts, facts.get("AXRole") in ("AXTextField", "AXTextArea") and is_focused(element))
        if not one or one["w"] < 1 or one["h"] < 1 or not (every or one["name"] or one["value"] or one["role"] == "field"):
            continue
        if every:
            one.update(depth=depth, raw={name: str(value) for name, value in facts.items() if name != "AXChildren" and value is not None})
        found.append(one)
    return found


def inside(items, box):
    """Those that can be seen in the window at least in part."""
    left, top, right, bottom = box
    return [i for i in items if i["x"] < right and i["y"] < bottom and i["x"] + i["w"] > left and i["y"] + i["h"] > top]


def _letters(text):
    return "".join(c for c in eyes.fold(text) if c.isalnum())


def by_label(fields, seen, name):
    """Fields that the tree gives no name, by the label that the tree holds as a text of its own right above them."""
    want, found = _letters(name), []
    for field in fields:
        above = [t for t in seen if t["role"] in ("text", "heading") and 0 <= field["y"] - (t["y"] + t["h"]) <= 26 and field["x"] - 16 <= t["x"] < field["x"] + field["w"]]
        # The nearest one only: a label further up belongs to something else.
        label = max(above, key=lambda t: t["y"] + t["h"], default=None)
        if label and want and _letters(label["name"]) == want:
            found.append({**field, "name": label["name"], "by": "label"})
    return found


def by_row(fields, seen, name):
    """The message box, when neither the tree nor its pale words tell it: the one nameless field on the row of its own buttons."""
    beside = next((i for i in seen if i["role"] == "button" and i["name"] == "Attach a file"), None)
    if not beside or not name.startswith("Message #"):
        return []
    middle = beside["y"] + beside["h"] / 2
    row = [f for f in fields if f["y"] - 12 <= middle <= f["y"] + f["h"] + 12]
    return [{**row[0], "name": name, "by": "its row"}] if len(row) == 1 else []


def by_hint(fields, lines, name):
    """Fields that the tree gives no name, found as a person finds them: by the words in them, or else by those right above."""
    want, found = _letters(name), []
    for field in fields:
        right, bottom = field["x"] + field["w"], field["y"] + field["h"]
        within = [w for w in lines if field["x"] - 2 <= w["x"] + w["w"] / 2 <= right + 2 and field["y"] - 2 <= w["y"] + w["h"] / 2 <= bottom + 2]
        above = [w for w in lines if 0 <= field["y"] - (w["y"] + w["h"]) <= 26 and field["x"] - 12 <= w["x"] <= right]
        for words in (within, above):
            told = max((w["name"] for w in words), key=len, default="")
            if want and want in _letters(told):
                found.append({**field, "name": told, "by": "picture"})
                break
    return found
