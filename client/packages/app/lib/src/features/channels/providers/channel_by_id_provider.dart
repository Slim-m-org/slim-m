// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One channel row by id, watched through the local store.
///
/// Replaces the pattern where several widgets each opened a stream over the
/// whole channels table and filtered to one id in the builder (CS3): every one
/// of them re-ran on any write to any channel. This family watches a single
/// indexed row instead, so a widget rebuilds only when its own channel changes,
/// and riverpod folds identical ids into one shared subscription.
///
/// Returns the raw row, or null when the channel is absent (or the value is not
/// loaded yet, read as `valueOrNull`). It never defaults to a display value,
/// because the call sites disagree on what an absent channel should render -
/// one hides, another shows "a call", another a blank-but-visible bar - so each
/// keeps its own fallback after reading from here.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show DiscordLinkMode;
import 'package:slimm_data/data.dart';

import '../../../providers/providers.dart';

final channelByIdProvider = StreamProvider.autoDispose.family<Channel?, String>((
  ref,
  channelId,
) {
  // Watch the store rather than await its future, the shape the call sites replaced used, so this re-runs when the store resolves instead of holding an async gap the widget-test clock never advances.
  final store = ref.watch(storeProvider).valueOrNull;
  if (store == null) return const Stream.empty();
  return store.watchChannelRow(channelId);
});

/// Whether the channel is a DM; false until its row loads, so only a confirmed DM reads true.
final channelIsDmProvider = Provider.autoDispose.family<bool, String>(
  (ref, channelId) => ref.watch(
    channelByIdProvider(channelId).select((c) => c.valueOrNull?.kind == 'dm'),
  ),
);

/// Which channel a private thread belongs to, in words for where another
/// channel has its topic; null for anything else, or while it is not known.
final privateThreadOriginProvider = Provider.autoDispose
    .family<String?, String>((ref, channelId) {
      final under = ref.watch(
        channelByIdProvider(
          channelId,
        ).select((c) => c.valueOrNull?.privateUnder),
      );
      if (under == null) return null;
      final name = ref.watch(
        channelByIdProvider(under).select((c) => c.valueOrNull?.name),
      );
      return name == null ? null : 'A private thread in #$name.';
    });

/// What a channel says of itself: its topic, and that Discord goes on in it.
extension ChannelAbout on Channel {
  String? get about {
    final isInStep = discordSync != null && discordSync != DiscordLinkMode.off;
    final parts = [
      if (topic case final topic? when topic.isNotEmpty) topic,
      if (isInStep) 'New messages from Discord appear here automatically.',
    ];
    return parts.isEmpty ? topic : parts.join('\n\n');
  }
}
