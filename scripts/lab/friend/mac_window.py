# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A window that shows the lab's clock pattern (pattern.py) 25 times a second: mac_window.py NUMBER BLOCK TOP"""
import sys
import time

import AppKit
import objc
from PyObjCTools import AppHelper

NUMBER, BLOCK, TOP = (int(v) for v in sys.argv[1:])
COLUMNS, EDGE = 16, 12


class Pattern(AppKit.NSView):
    def isFlipped(self):
        return True

    def drawRect_(self, _):
        bits = NUMBER << 14 | int(time.time() * 100) % 16384
        AppKit.NSColor.colorWithSRGBRed_green_blue_alpha_(0.3, 0.5, 0.4, 1).set()
        AppKit.NSRectFill(self.bounds())
        for column in range(COLUMNS):
            on = bits >> (COLUMNS - 1 - column) & 1
            for row, white in enumerate((column % 2 == 0, on, not on, column % 2 == 1)):
                (AppKit.NSColor.whiteColor() if white else AppKit.NSColor.blackColor()).set()
                AppKit.NSRectFill(AppKit.NSMakeRect(EDGE + column * BLOCK, EDGE + row * BLOCK, BLOCK, BLOCK))

    @objc.python_method
    def begin(self):
        AppKit.NSTimer.scheduledTimerWithTimeInterval_target_selector_userInfo_repeats_(0.04, self, "again:", None, True)

    def again_(self, _):
        self.setNeedsDisplay_(True)


app = AppKit.NSApplication.sharedApplication()
app.setActivationPolicy_(AppKit.NSApplicationActivationPolicyAccessory)
high = AppKit.NSScreen.mainScreen().frame().size.height
size = AppKit.NSMakeSize(COLUMNS * BLOCK + 2 * EDGE, 4 * BLOCK + 2 * EDGE)
window = AppKit.NSWindow.alloc().initWithContentRect_styleMask_backing_defer_(
    AppKit.NSMakeRect(20, high - TOP - size.height, size.width, size.height), AppKit.NSWindowStyleMaskTitled, AppKit.NSBackingStoreBuffered, False)
window.setTitle_("Lab pattern")
view = Pattern.alloc().initWithFrame_(AppKit.NSMakeRect(0, 0, size.width, size.height))
window.setContentView_(view)
window.orderFrontRegardless()
view.begin()
AppHelper.runEventLoop()
