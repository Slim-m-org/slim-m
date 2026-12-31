// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How far a copy is, said the same way wherever it is shown.
library;

import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import 'host_move.dart';
import 'move_server_news.dart';
import 'move_server_steps.dart';

/// Going on after a pause repeats the first steps quickly, so the highest
/// share of a copy that was seen stands.
class HighestShare {
  String? _importId;
  double _highest = 0;
  bool _isOfHost = false;

  /// With the host's bot it is the number on the [host]'s page, which knows
  /// the files too, so that nobody reads two of them about one copy.
  double of(DiscordImport import, [DiscordHostMove? host]) {
    if (_importId != import.id) {
      _importId = import.id;
      _highest = 0;
      _isOfHost = false;
    }
    final told = import.botOfHost ? host?.percent : null;
    _isOfHost = _isOfHost || told != null;
    // While the host does not answer, the last number stands.
    if (told == null && _isOfHost) return _highest;
    final now = told == null ? wholeShare(import) : told / 100;
    return _highest = math.max(_highest, now);
  }
}

final highestShareProvider = Provider<HighestShare>((ref) => HighestShare());

/// What the line above the channels says, and how much of its bar is filled.
typedef CopyLine = ({
  String words,
  double share,
  bool isPaused,
  bool needsOwner,
});

/// Null for everybody but the owner, and unless a copy runs or rests.
final copyLineProvider = Provider.autoDispose<CopyLine?>((ref) {
  final overview = ref.watch(latestImportOverviewProvider).valueOrNull;
  final import = overview?.import;
  if (import == null) return null;
  final isPaused = import.state == DiscordImportState.paused;
  if (!isPaused && import.state != DiscordImportState.running) return null;
  final host = overview?.hostMove;
  final share = ref.watch(highestShareProvider).of(import, host);
  final percent = (share * 100).round();
  final needsOwner = import.botOfHost && host?.repair != null;
  final from = import.origin.label;
  return (
    words: needsOwner
        ? 'Copy needs you, $percent%'
        : isPaused
        ? '$from copy paused, $percent%'
        : 'Copying from $from, $percent%',
    share: percent / 100,
    isPaused: isPaused,
    needsOwner: needsOwner,
  );
});
