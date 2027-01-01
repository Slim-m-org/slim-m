// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one place a tapped link leaves the app for the system browser.
///
/// Only a plain http or https URL gets out. A scheme that would open another
/// app (`intent:`, `file:`, `mailto:`, an app scheme) is refused here so a
/// change to that policy is made once, not in every widget that has a link.
library;

import 'package:url_launcher/url_launcher.dart';

/// What [openExternalHttpUrl] hands a URL to; [launchUrl] in the app.
typedef ExternalUrlLauncher = Future<bool> Function(Uri url, {LaunchMode mode});

/// [launchUrl] under the [ExternalUrlLauncher] shape, for use as a default.
Future<bool> defaultExternalUrlLauncher(
  Uri url, {
  LaunchMode mode = LaunchMode.platformDefault,
}) => launchUrl(url, mode: mode);

/// Opens [rawUrl] outside the app if it is http or https, and ignores
/// anything else, including a string that does not parse. False when nothing
/// was opened.
Future<bool> openExternalHttpUrl(
  String rawUrl, {
  ExternalUrlLauncher launcher = launchUrl,
}) async {
  final uri = Uri.tryParse(rawUrl);
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
    return false;
  }
  return launcher(uri, mode: LaunchMode.externalApplication);
}

/// Opens a page that leads back here: in place of the app in a browser, so that
/// nobody ends up with two tabs of it, and in the browser from an installed app.
Future<bool> openPageThatLeadsBack(Uri url) => launchUrl(
  url,
  mode: LaunchMode.externalApplication,
  webOnlyWindowName: '_self',
);

/// Opens Steam on the game with [appId] (`steam://run/<id>`), which shows the
/// store page when the viewer does not own it, and only for a positive
/// integer id. The other non-http scheme that leaves the app is `spotify:`,
/// from `openInSpotify` with an id checked the same way.
Future<void> openSteamGame(
  int appId, {
  ExternalUrlLauncher launcher = launchUrl,
}) async {
  if (appId <= 0) return;
  await launcher(
    Uri.parse('steam://run/$appId'),
    mode: LaunchMode.externalApplication,
  );
}
