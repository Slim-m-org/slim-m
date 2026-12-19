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

  @override
  Widget build(BuildContext context) =>
      throw UnsupportedError('the web app frame exists only on the web');
}
