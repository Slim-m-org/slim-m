// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The admin's limit on custom emoji, and whether it leaves room for one more.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/live_events.dart';
import '../../../providers/providers.dart';
import '../../../sync/providers/sync_status.dart';
import '../../emoji/providers/space_emoji_provider.dart';

/// `GET /space/emoji-limit`, 0 for none and null from a server too old to have one.
final customEmojiLimitProvider = FutureProvider.autoDispose<int?>((ref) async {
  ref.watch(syncResyncProvider);
  final changes = ref.read(liveEventsProvider).listen((event) {
    if (event is api.SpaceSettingsChanged) ref.invalidateSelf();
  });
  ref.onDispose(changes.cancel);
  try {
    return await ref.watch(apiProvider).spaceEmojiLimit();
  } on api.NotFoundException catch (error, stack) {
    api.AppLog.swallowed(
      api.LogTag.ui,
      'This server has no emoji limit to show',
      error,
      stack,
    );
    return null;
  }
});

/// Whether the Space holds as many emoji as its limit, or more. False while either is unknown.
final customEmojiFullProvider = Provider.autoDispose<bool>((ref) {
  final limit = ref.watch(customEmojiLimitProvider).valueOrNull ?? 0;
  return limit > 0 && ref.watch(spaceEmojiProvider).length >= limit;
});
