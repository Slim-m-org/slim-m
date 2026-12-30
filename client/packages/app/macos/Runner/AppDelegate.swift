import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  /// AppKit also asks after a window is merely ordered out (closed to the menu
  /// bar), so only a real close of the main window ends the app.
  override func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool {
    return (mainFlutterWindow as? MainFlutterWindow)?.wasClosed ?? false
  }

  override func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
    // The window itself is asked, as the menu bar item has a window of its own.
    if let window = mainFlutterWindow, !window.isVisible, !window.isMiniaturized {
      window.makeKeyAndOrderFront(nil)
    }
    return true
  }

  override func applicationSupportsSecureRestorableState(_: NSApplication) -> Bool {
    return true
  }
}
