// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A Discord address of one message, and where the copy of that message is.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/cache_for.dart';
import '../../../providers/providers.dart';

final _discordMessage = RegExp(
  r'^https?://(?:(?:ptb|canary)\.)?discord(?:app)?\.com'
  r'/channels/[0-9]{1,20}/[0-9]{1,20}/([0-9]{1,20})/?$',
);

/// Discord's number of the message [url] leads to, or null when it leads to none.
String? discordMessageNumber(String url) =>
    _discordMessage.firstMatch(url)?.group(1);

/// Held past the last watcher, so scrolling does not ask again for every link.
final _recentPlaces = KeepAliveCache(256);

/// Null when there is no copy the reader may see, and also when the server
/// cannot say: the link then stays a link to Discord.
final copiedMessageProvider = FutureProvider.autoDispose
    .family<api.CopiedMessagePlace?, String>((ref, number) async {
      _recentPlaces.hold(ref, number);
      try {
        return await ref.watch(apiProvider).findCopiedMessage(number);
      } on api.ApiException {
        _recentPlaces.release(number);
        return null;
      }
    });
