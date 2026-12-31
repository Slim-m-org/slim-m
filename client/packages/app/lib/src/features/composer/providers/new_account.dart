// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the composer holds back from a new account, and until when.
///
/// The server decides and refuses; this only says so before anything is sent.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../format.dart';
import '../../../message_preview.dart';
import '../../../providers/providers.dart';

/// When the caller's limits end by this device's clock, or null for none.
///
/// Counted from the server's seconds left, so a wrong device clock only
/// shifts the time shown.
final newAccountUntilProvider = Provider<DateTime?>((ref) {
  final me = ref.watch(meProvider).valueOrNull;
  final left = me?.newAccountSecondsLeft;
  if (me == null || left == null || left <= 0) return null;
  final now = DateTime.now();
  final until = (meAnsweredAt[me] ?? now).add(Duration(seconds: left));
  if (!until.isAfter(now)) return null;
  final expiry = Timer(until.difference(now), () => ref.invalidate(meProvider));
  ref.onDispose(expiry.cancel);
  return until;
});

final _link = RegExp('https?://', caseSensitive: false);
final _crowd = RegExp(r'(^|[^\w@])@(everyone|here)\b');

/// "14:05", "14:05 tomorrow" or "2026-12-30 14:05".
String newAccountWhen(
  DateTime until, {
  required bool use24Hour,
  DateTime? now,
}) {
  final today = now ?? DateTime.now();
  final clock = formatClock(until, use24Hour: use24Hour);
  bool sameDay(DateTime day) =>
      until.year == day.year &&
      until.month == day.month &&
      until.day == day.day;
  if (sameDay(today)) return clock;
  if (sameDay(DateTime(today.year, today.month, today.day + 1))) {
    return '$clock tomorrow';
  }
  return '${formatDay(until.millisecondsSinceEpoch)} $clock';
}

/// Whether [text] cannot be sent yet. A command is left to the server.
bool newAccountHoldsText(String text) {
  if (text.trimLeft().startsWith('/')) return false;
  final prose = proseOutsideCode(text);
  return _link.hasMatch(prose) || _crowd.hasMatch(prose);
}

/// The line above the composer: what [text] needs, or what is held back at all.
String newAccountSentence(String text, String when) {
  if (newAccountHoldsText(text)) {
    final linked = _link.hasMatch(proseOutsideCode(text));
    final part = linked ? 'the link' : 'the mention';
    return 'Take $part out to send. New accounts can use it from $when.';
  }
  return 'New accounts can\'t send links or files until $when.';
}

String newAccountFileSentence(DateTime until, {required bool use24Hour}) =>
    '$_filesHeld${newAccountWhen(until, use24Hour: use24Hour)}.';

const _filesHeld = 'New accounts can\'t send files or pictures until ';

bool isNewAccountFileSentence(String? sentence) =>
    sentence != null && sentence.startsWith(_filesHeld);
