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

/// Null until it is known, and false from a server that cannot say. It turns
/// false only once what came last is loaded, so the start shown then is one.
final historyIsCopyingProvider = Provider.autoDispose.family<bool?, String>((
  ref,
  channelId,
) {
  final canSay = ref.watch(
    serverInfoProvider.select(
      (info) => info.valueOrNull?.capabilities?.contains(historyCopy) ?? false,
    ),
  );
  return canSay ? ref.watch(_copyProvider(channelId)) : false;
});

final _copyProvider = NotifierProvider.autoDispose
    .family<_HistoryCopy, bool?, String>(_HistoryCopy.new);

class _HistoryCopy extends AutoDisposeFamilyNotifier<bool?, String> {
  late ChannelHistoryController _history;
  Timer? _next;
  bool _isGone = false;

  @override
  bool? build(String arg) {
    // Kept, so an answer that comes after the reader left still marks the start as open.
    _history = ref.read(channelHistoryProvider(arg).notifier);
    ref.onDispose(() {
      _isGone = true;
      _next?.cancel();
    });
    unawaited(_ask());
    return null;
  }

  Future<void> _ask() async {
    final isCopying = await _answer();
    if (isCopying != false) _history.startMayMove = true;
    if (_isGone) return;
    if (isCopying ?? false) state = true;
    // More may have come since the last answer, also with the one that ends it.
    final isLoaded =
        !_history.startMayMove ||
        (isCopying != null && await _history.loadCopied());
    if (isCopying == false && isLoaded) _history.startMayMove = false;
    if (_isGone) return;
    if (isCopying == false && isLoaded) {
      state = false;
    } else {
      _next = Timer(historyCopyInterval, () => unawaited(_ask()));
    }
  }

  /// Null when no answer came. A refusal is one: this reader has no copy to wait for.
  Future<bool?> _answer() async {
    try {
      return await ref.read(apiProvider).isHistoryCopying(arg);
    } on NotFoundException {
      return false;
    } on ForbiddenException {
      return false;
    } on Object catch (error, stack) {
      reportFailure(LogTag.data, 'ask whether history is copied', error, stack);
      return null;
    }
  }
}
