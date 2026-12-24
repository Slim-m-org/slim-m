// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The browser half of `web_page.dart`.
///
/// `version.json` is resolved against the document's `<base href>`, not
/// `Uri.base`: under path routing the latter is the current route, and
/// `channels/version.json` is not where the image serves it.
library;

import 'dart:convert';
import 'dart:js_interop';

import 'package:http/http.dart' as http;
import 'package:web/web.dart' as web;
import 'package:slimm_api/api.dart' show AppLog, LogTag;

Future<String?> fetchLiveWebBuild() async {
  try {
    final url = Uri.parse(
      web.document.baseURI,
    ).resolve('version.json?t=${DateTime.now().millisecondsSinceEpoch}');
    final res = await http
        .get(url, headers: const {'cache-control': 'no-cache'})
        .timeout(const Duration(seconds: 10));
    if (res.statusCode != 200) return null;
    final body = jsonDecode(res.body);
    final build = body is Map ? body['build'] : null;
    return build is String && build.isNotEmpty ? build : null;
  } on Object catch (error, stack) {
    AppLog.swallowed(
      LogTag.platform,
      'Could not check for a newer web build',
      error,
      stack,
    );
    // A failed poll is silence; the next tick or tab focus tries again.
    return null;
  }
}

void reloadPage() => web.window.location.reload();

/// Starts the page over on a same-page address change that [wanted] picks, which no load would otherwise read.
void reloadOnAddress(
  bool Function(Uri address) wanted,
) => web.window.addEventListener(
  'hashchange',
  (web.HashChangeEvent event) {
    final address = Uri.tryParse(event.newURL);
    if (address == null || !wanted(address)) return;
    // The router may have rewritten the address by now, so it is put back before the load.
    rewriteAddress(address);
    reloadPage();
  }.toJS,
);

/// Replaces the current history entry's address, leaving its state as it was.
void rewriteAddress(Uri address) => web.window.history.replaceState(
  web.window.history.state,
  '',
  address.toString(),
);
