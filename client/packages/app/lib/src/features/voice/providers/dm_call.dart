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

import '../../../providers/providers.dart' show storeProvider;
import '../../../push/providers/push_content_preview_settings.dart';
import '../../../routing/router.dart';
import '../../../routing/routes.dart';
import '../../channels/providers/channel_by_id_provider.dart';
import 'other_audio_setting.dart';

final dmCallOpenProvider = StateProvider<String?>((ref) => null);

/// Shows [channelId] with its call pane open, for an answer given outside the page.
void openDmCall(Ref ref, String channelId) {
  ref.read(dmCallOpenProvider.notifier).state = channelId;
  ref.read(routerProvider).go(Routes.channel(channelId));
}

/// Whether [channelId] is a DM, judged from what the app already holds so a read never starts a fetch.
bool isDirectCall(Ref ref, String channelId) =>
    ref.read(dmCallOpenProvider) == channelId ||
    (ref.exists(channelIsDmProvider(channelId)) &&
        ref.read(channelIsDmProvider(channelId)));

/// Whether the lock screen may name a call's channel: only while the member shows message text there.
final callTitleShowsChannelProvider = Provider<bool>(
  (ref) => ref.watch(pushContentPreviewSettingsProvider) == true,
);

/// Tells [onTitle] what the lock screen calls the call, now and as it changes: the channel's name, or a plain "Voice call" when it has none or the member hides message text on the lock screen.
void Function() watchCallTitle(
  Ref ref,
  String channelId,
  void Function(String title) onTitle,
) {
  // Only a phone draws the call's name, so elsewhere there is no row to watch.
  if (!ref.read(otherAudioSettingAvailableProvider) ||
      ref.read(storeProvider).valueOrNull == null) {
    onTitle('Voice call');
    return () {};
  }
  String current() {
    if (!ref.read(callTitleShowsChannelProvider)) return 'Voice call';
    final channel = ref.read(channelByIdProvider(channelId)).valueOrNull;
    final name = channel?.name.trim() ?? '';
    return name.isEmpty ? 'Voice call' : name;
  }

  final channel = ref.listen(
    channelByIdProvider(channelId),
    (_, _) => onTitle(current()),
  );
  final privacy = ref.listen(
    callTitleShowsChannelProvider,
    (_, _) => onTitle(current()),
  );
  onTitle(current());
  return () {
    channel.close();
    privacy.close();
  };
}
