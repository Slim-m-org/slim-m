// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#ifndef RUNNER_WEB_APP_CHANNEL_H_
#define RUNNER_WEB_APP_CHANNEL_H_

#include <flutter/binary_messenger.h>
#include <windows.h>

/// Serves `top.npcserver.slimm/web_app` (decision 0149): a module's web page in
/// a real child window of [window] over the rectangle Dart names, above
/// [view], the Flutter view. "probe" answers false without the WebView2
/// runtime. The page's state is reported back as the "event" method.
void RegisterWebAppChannel(flutter::BinaryMessenger* messenger, HWND window,
                           HWND view);

/// Passes the main window's messages on, so the page follows the window and
/// keeps the keyboard across an alt-tab.
void HandleWebAppWindowMessage(UINT message, WPARAM wparam);

/// Closes the page while the engine still runs, so no WebView2 object
/// outlives COM.
void ShutdownWebApp();

#endif  // RUNNER_WEB_APP_CHANNEL_H_
