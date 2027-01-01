# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A small native window that says what reaches its view: mac_native.py accepts|refuses|covered
`covered` is a view that accepts the first mouse under a plain view of the same size that does not say anything about it."""
import sys

import AppKit
from PyObjCTools import AppHelper

KIND = sys.argv[1]
WIDE, HIGH = 280, 120


class Listens(AppKit.NSView):
    def acceptsFirstMouse_(self, _):
        return KIND != "refuses"

    def mouseDown_(self, _):
        print("down", flush=True)

    def mouseUp_(self, _):
        print("up", flush=True)

    def drawRect_(self, _):
        AppKit.NSColor.systemTealColor().set()
        AppKit.NSRectFill(self.bounds())


app = AppKit.NSApplication.sharedApplication()
app.setActivationPolicy_(AppKit.NSApplicationActivationPolicyRegular)
high = AppKit.NSScreen.mainScreen().frame().size.height
window = AppKit.NSWindow.alloc().initWithContentRect_styleMask_backing_defer_(
    AppKit.NSMakeRect(500, high - 300 - HIGH, WIDE, HIGH), AppKit.NSWindowStyleMaskTitled, AppKit.NSBackingStoreBuffered, False)
window.setTitle_(f"Lab {KIND}")
view = Listens.alloc().initWithFrame_(AppKit.NSMakeRect(0, 0, WIDE, HIGH))
if KIND == "covered":
    view.addSubview_(AppKit.NSView.alloc().initWithFrame_(AppKit.NSMakeRect(0, 0, WIDE, HIGH)))
window.setContentView_(view)
window.makeKeyAndOrderFront_(None)
app.activateIgnoringOtherApps_(True)
AppHelper.runEventLoop()
