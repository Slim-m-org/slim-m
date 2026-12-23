// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether a channel is still being filled with what it held on Discord. The
/// newest messages come first, so its oldest one here is not its first yet.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../providers/providers.dart';
import '../../../providers/server_info.dart';
import 'channel_history.dart';

const historyCopyInterval = Duration(seconds: 15);

/// False until the server says otherwise, and from one that cannot say.
final historyIsCopyingProvider = Provider.autoDispose.family<bool, String>((
  ref,
  channelId,
) {
  final canSay = ref.watch(
    serverInfoProvider.select(
      (info) => info.valueOrNull?.capabilities?.contains(historyCopy) ?? false,
    ),
  );
  return canSay && ref.watch(_copyProvider(channelId));
});

final _copyProvider = NotifierProvider.autoDispose
    .family<_HistoryCopy, bool, String>(_HistoryCopy.new);

class _HistoryCopy extends AutoDisposeFamilyNotifier<bool, String> {
  Timer? _next;
  bool _isGone = false;

  @override
  bool build(String arg) {
    ref.onDispose(() {
      _isGone = true;
      _next?.cancel();
    });
    unawaited(_ask(was: false));
    return false;
  }

  Future<void> _ask({required bool was}) async {
    var isCopying = was;
    try {
      isCopying = await ref.read(apiProvider).isHistoryCopying(arg);
    } on Object catch (error, stack) {
      reportFailure(LogTag.data, 'ask whether history is copied', error, stack);
    }
    if (_isGone) return;
    state = isCopying;
    if (isCopying) {
      _next = Timer(historyCopyInterval, () => unawaited(_ask(was: true)));
    }
    if (!was) return;
    // More may have come since the last answer, also with the one that ends it.
    final history = ref.read(channelHistoryProvider(arg).notifier);
    unawaited(history.loadOlder(again: true));
  }
}
