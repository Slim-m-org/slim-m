// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#ifndef RUNNER_WEB_APP_CHANNEL_H_
#define RUNNER_WEB_APP_CHANNEL_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

/// The native half of web_app_host.dart (decision 0149): one WebKitGTK view,
/// added to [overlay] and allocated over the rectangle Dart reports, so it is
/// really on screen with the keyboard, the mouse and the pointer lock. It is
/// separate from the YouTube player, and it never uses the focus refusal the
/// player does. "probe" answers false where WebKitGTK cannot load.
void web_app_channel_register(FlBinaryMessenger* messenger,
                              GtkOverlay* overlay);

#endif  // RUNNER_WEB_APP_CHANNEL_H_
