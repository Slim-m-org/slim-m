// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The words and sums the screens for moving a server share.
library;

import 'dart:math' as math;

import 'package:slimm_api/api.dart';

import '../../../format.dart';

/// `1 channel`, `1,204 channels`.
String countOf(int n, String one, String many) =>
    '${formatCount(n)} ${n == 1 ? one : many}';

/// "about 3 minutes": what is known this roughly should not look exact.
String roughTime(int seconds) {
  if (seconds < 60) return 'less than a minute';
  final minutes = (seconds / 60).round();
  if (minutes < 90) return 'about ${countOf(minutes, 'minute', 'minutes')}';
  return 'about ${countOf((minutes / 60).round(), 'hour', 'hours')}';
}

/// Discord hands out this many messages a second for each channel.
const _messagesPerSecond = 100;

/// Channels are read side by side, so the largest decides; null when Discord
/// counted none of them.
int? estimatedSeconds(Iterable<DiscordImportChannel> chosen) {
  final counts = [
    for (final channel in chosen)
      if (channel.messages case final messages?) messages,
  ];
  if (counts.isEmpty) return null;
  return (counts.reduce(math.max) / _messagesPerSecond).ceil();
}

/// How much is copied, at most 1 because Discord's own count is not exact.
double copiedShare(DiscordImportProgress progress) =>
    progress.messagesExpected <= 0
    ? 0
    : math.min(1, progress.messages / progress.messagesExpected);

/// What it is doing, for a `phase` from the server.
String phaseWords(String phase) => switch (phase) {
  'structure' => 'Making the channels and roles.',
  'people' => 'Bringing the people over.',
  'history' => 'Copying the messages.',
  'finishing' => 'Checking that nothing is missing.',
  _ => 'Copying.',
};

/// [name] without what a keyboard may not have, such as an emoji; the whole
/// name when nothing else is in it.
String typeableName(String name) {
  final words = name
      .replaceAll(RegExp(r'[^\p{L}\p{M}\p{N}\p{P}\s]', unicode: true), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return words.isEmpty ? name.trim() : words;
}
