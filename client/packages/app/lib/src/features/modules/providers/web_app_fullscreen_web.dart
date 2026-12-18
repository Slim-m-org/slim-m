// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:js_interop';

import 'package:slimm_api/api.dart' show AppLog, LogTag;
import 'package:web/web.dart' as web;

/// Whether the tab is full screen now.
Future<bool> webAppIsFullscreen() async =>
    web.document.fullscreenElement != null;

/// Every change, whoever made it: Escape leaves full screen without the app.
Stream<bool> webAppFullscreenChanges() =>
    const web.EventStreamProvider<web.Event>('fullscreenchange')
        .forTarget(web.document)
        .map((_) => web.document.fullscreenElement != null);

/// Puts the tab into or out of full screen.
Future<void> setWebAppFullscreen(bool on) async {
  try {
    if (on) {
      await web.document.documentElement?.requestFullscreen().toDart;
    } else if (web.document.fullscreenElement != null) {
      await web.document.exitFullscreen().toDart;
    }
  } on Object catch (error, stack) {
    // A browser may refuse; the header button then simply does nothing.
    AppLog.swallowed(
      LogTag.ui,
      'The browser refused to change full screen',
      error,
      stack,
    );
  }
}
