// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The DM channel whose call pane is open, or null.
///
/// Split out of `screens/dm_call_pane.dart` (which still exports it, so
/// nothing importing it from there needs to change) so
/// `screens/voice_join_preview.dart`'s recap screen can read it too, without
/// a cyclic import between the two screen files: `dm_call_pane.dart` already
/// imports `voice_screen.dart` to embed the call itself.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import '../../channels/providers/channel_by_id_provider.dart';

final dmCallOpenProvider = StateProvider<String?>((ref) => null);

/// Whether [channelId] is a DM, judged from what the app already holds so a read never starts a fetch.
bool isDirectCall(Ref ref, String channelId) =>
    ref.read(dmCallOpenProvider) == channelId ||
    (ref.exists(channelIsDmProvider(channelId)) &&
        ref.read(channelIsDmProvider(channelId)));

/// What the lock screen calls the call: the channel's name, or a plain "Voice call" when it has none yet.
Future<String> callTitle(Ref ref, String channelId) async {
  try {
    final channel = await ref
        .read(channelByIdProvider(channelId).future)
        .timeout(const Duration(seconds: 2));
    final name = channel?.name.trim() ?? '';
    return name.isEmpty ? 'Voice call' : name;
  } on Object catch (error, stack) {
    AppLog.swallowed(LogTag.voice, 'No name for the call yet', error, stack);
    return 'Voice call';
  }
}
