// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'package:flutter/widgets.dart';

import '../providers/web_app_picture.dart' show PageMessageHandler;

/// Never built off the web; the screen picks the native view or the browser there.
class WebAppFrame extends StatelessWidget {
  const WebAppFrame({
    super.key,
    required this.url,
    this.onLoaded,
    this.onNavigated,
    this.onLeave,
    this.onPageMessage,
    this.blocked = false,
    this.covered = false,
    this.hidden = false,
    this.takesKeyboard = true,
  });

  final String url;
  final VoidCallback? onLoaded;

  /// The frame loaded a second time, so the page took itself somewhere else.
  final VoidCallback? onNavigated;

  /// The page asked to be closed, with its own leave button.
  final VoidCallback? onLeave;

  /// What the page posted to its parent; the reply goes back to the page.
  final PageMessageHandler? onPageMessage;

  /// Something in the app chrome is over the page: no pointer, no keyboard.
  final bool blocked;

  /// A sheet or dialog is above the page: it is not drawn, and still loaded.
  final bool covered;

  /// Not shown at all, as in the slim bar; the page is told it is hidden.
  final bool hidden;

  /// Whether the frame takes the keyboard when it loads or its cover lifts; a small window must not.
  final bool takesKeyboard;

  @override
  Widget build(BuildContext context) =>
      throw UnsupportedError('the web app frame exists only on the web');
}
