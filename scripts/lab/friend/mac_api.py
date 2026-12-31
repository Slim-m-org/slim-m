# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The few calls into macOS that the Mac friend needs: the tree for screen readers, pointer, keys, windows and the clipboard. No decisions here."""
import time

import ApplicationServices as AX
import Quartz
from AppKit import NSPasteboard
from Foundation import NSData

ASKED = ["AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXValue", "AXPlaceholderValue", "AXHelp", "AXEnabled", "AXSelected", "AXPosition", "AXSize", "AXChildren"]


def _plain(value):
    """An attribute as Python knows it; None for one that the element does not have."""
    if not isinstance(value, AX.AXValueRef):
        return value
    kind = AX.AXValueGetType(value)
    if kind not in (AX.kAXValueCGPointType, AX.kAXValueCGSizeType):
        return None
    good, pair = AX.AXValueGetValue(value, kind, None)
    return tuple(pair) if good else None


def app(pid):
    element = AX.AXUIElementCreateApplication(pid)
    AX.AXUIElementSetMessagingTimeout(element, 3.0)
    return element


def get(element, name):
    error, value = AX.AXUIElementCopyAttributeValue(element, name, None)
    return None if error else _plain(value)


def attributes(element):
    """All of ASKED in one question; empty when the element went away."""
    error, values = AX.AXUIElementCopyMultipleAttributeValues(element, ASKED, 0, None)
    return {} if error or values is None else {name: _plain(value) for name, value in zip(ASKED, values)}


def put(element, name, value):
    """Tells the error number, 0 when it worked."""
    if name == "AXSize":
        value = AX.AXValueCreate(AX.kAXValueCGSizeType, Quartz.CGSize(*value))
    elif name == "AXPosition":
        value = AX.AXValueCreate(AX.kAXValueCGPointType, Quartz.CGPoint(*value))
    return AX.AXUIElementSetAttributeValue(element, name, value)


def press(element):
    return AX.AXUIElementPerformAction(element, "AXPress")


def rights():
    """What this helper itself may do."""
    return {"use the tree": bool(AX.AXIsProcessTrusted()), "move the pointer": bool(Quartz.CGPreflightPostEventAccess()), "see the screen": bool(Quartz.CGPreflightScreenCaptureAccess())}


def windows():
    """Every window on the screen, the front one first."""
    listed = Quartz.CGWindowListCopyWindowInfo(Quartz.kCGWindowListOptionOnScreenOnly | Quartz.kCGWindowListExcludeDesktopElements, Quartz.kCGNullWindowID) or []
    return [{"owner": str(w.get("kCGWindowOwnerName", "")), "pid": int(w["kCGWindowOwnerPID"]), "layer": int(w["kCGWindowLayer"]), "title": str(w.get("kCGWindowName", "") or ""),
             **{to: float(w["kCGWindowBounds"][key]) for to, key in (("x", "X"), ("y", "Y"), ("w", "Width"), ("h", "Height"))}} for w in listed if float(w.get("kCGWindowAlpha", 1)) > 0]


def display():
    box = Quartz.CGDisplayBounds(Quartz.CGMainDisplayID())
    return int(box.size.width), int(box.size.height)


def displays():
    """Every size the screen can take."""
    modes = Quartz.CGDisplayCopyAllDisplayModes(Quartz.CGMainDisplayID(), None) or []
    return sorted({(Quartz.CGDisplayModeGetWidth(m), Quartz.CGDisplayModeGetHeight(m)) for m in modes})


def enlarge(width, height):
    """The smallest size of the screen that has room for this much; tells the size it has now."""
    main = Quartz.CGMainDisplayID()
    fits = [m for m in Quartz.CGDisplayCopyAllDisplayModes(main, None) or [] if Quartz.CGDisplayModeGetWidth(m) >= width and Quartz.CGDisplayModeGetHeight(m) >= height]
    if fits and (display()[0] < width or display()[1] < height):
        Quartz.CGDisplaySetDisplayMode(main, min(fits, key=lambda m: (Quartz.CGDisplayModeGetWidth(m) * Quartz.CGDisplayModeGetHeight(m), Quartz.CGDisplayModeGetPixelWidth(m))), None)
        time.sleep(2)
    return display()


def _post(event, flags=None):
    if flags is not None:
        Quartz.CGEventSetFlags(event, flags)
    Quartz.CGEventPost(Quartz.kCGHIDEventTap, event)


def pointer(kind, x, y, right=False):
    """kind is move, down or up."""
    button = Quartz.kCGMouseButtonRight if right else Quartz.kCGMouseButtonLeft
    kinds = {"move": Quartz.kCGEventMouseMoved, "down": Quartz.kCGEventRightMouseDown if right else Quartz.kCGEventLeftMouseDown, "up": Quartz.kCGEventRightMouseUp if right else Quartz.kCGEventLeftMouseUp}
    event = Quartz.CGEventCreateMouseEvent(None, kinds[kind], Quartz.CGPoint(x, y), button)
    if kind != "move":
        Quartz.CGEventSetIntegerValueField(event, Quartz.kCGMouseEventClickState, 1)
    _post(event, 0)  # A made event takes over whatever modifier keys the system still thinks are down.


# A real keyboard also says which side's key it is, in the low bits (IOKit's NX_DEVICEL*KEYMASK); Flutter hears a held key by those alone.
FLAGS = {"Command": Quartz.kCGEventFlagMaskCommand | 0x8, "Shift": Quartz.kCGEventFlagMaskShift | 0x2, "Alt": Quartz.kCGEventFlagMaskAlternate | 0x20, "Ctrl": Quartz.kCGEventFlagMaskControl | 0x1}


def key(code, down, held=(), text=None):
    """One key goes down or up while `held` ones are down. `text` is for a character that the keyboard does not have."""
    event = Quartz.CGEventCreateKeyboardEvent(None, code, down)
    if text is not None:
        Quartz.CGEventKeyboardSetUnicodeString(event, len(text.encode("utf-16-le")) // 2, text)
    _post(event, sum(FLAGS[name] for name in held))


def wheel(dy):
    _post(Quartz.CGEventCreateScrollWheelEvent(None, Quartz.kCGScrollEventUnitPixel, 1, int(dy)))


def copy_png(data):
    board = NSPasteboard.generalPasteboard()
    board.clearContents()
    return bool(board.setData_forType_(NSData.dataWithBytes_length_(data, len(data)), "public.png"))
