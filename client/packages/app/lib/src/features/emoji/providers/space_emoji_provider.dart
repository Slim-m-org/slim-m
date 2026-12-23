// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whose an emoji is: the Space's, which people type and pick, or a bot's own, which only that
/// bot writes. `customEmojiProvider` has both, since a message may show either.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show CustomEmoji;

import '../../../providers/admin_providers.dart';

/// Empty while the set is loading or could not be read; `customEmojiProvider` tells which.
final spaceEmojiProvider = Provider.autoDispose<List<CustomEmoji>>(
  (ref) => _those(ref, (one) => one.bot == null),
);

/// The emoji that the bot with this user id brought along.
final botEmojiProvider = Provider.autoDispose.family<List<CustomEmoji>, String>(
  (ref, botId) => _those(ref, (one) => one.bot?.id == botId),
);

/// The same list until the set itself changes, so a reload or a failed read does not rebuild a picker.
List<CustomEmoji> _those(Ref ref, bool Function(CustomEmoji) wanted) {
  final all = ref.watch(customEmojiProvider.select((set) => set.valueOrNull));
  return all == null ? const [] : all.where(wanted).toList(growable: false);
}
