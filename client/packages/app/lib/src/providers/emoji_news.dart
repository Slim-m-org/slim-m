// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// When the emoji list is read again after `emoji.changed`: spread out, one read at a time.
library;

import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import 'live_events.dart';

/// Everybody hears of a change together, so each waits its own share of this before reading.
@visibleForTesting
var emojiNewsSpread = const Duration(seconds: 2);

/// A count that moves when the list is worth reading again.
final emojiNewsProvider = NotifierProvider.autoDispose<EmojiNews, int>(
  EmojiNews.new,
);

class EmojiNews extends AutoDisposeNotifier<int> {
  Future<void>? _reading;
  Timer? _wait;
  var _due = false;

  @override
  int build() {
    final changes = ref.read(liveEventsProvider).listen((event) {
      if (event is api.EmojiChanged) _changed();
    });
    var gone = false;
    ref.onDispose(() {
      gone = true;
      _wait?.cancel();
      _due = false;
      changes.cancel();
    });
    _isGone = () => gone;
    return 0;
  }

  late bool Function() _isGone;

  /// The list's own read, so the next one starts after it rather than beside it.
  void reading(Future<Object?> read) {
    _reading = read.then((_) {}, onError: (_) {});
  }

  void _changed() {
    if (_due) return;
    _due = true;
    final share = Random().nextInt(emojiNewsSpread.inMilliseconds + 1);
    final gone = _isGone;
    _wait = Timer(Duration(milliseconds: share), () async {
      await _reading;
      if (gone()) return;
      // First, so that a change during the next read is read again after it.
      _due = false;
      state++;
    });
  }
}
