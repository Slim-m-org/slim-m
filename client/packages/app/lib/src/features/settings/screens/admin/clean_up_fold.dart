// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// When the server last tidied up after itself, on Server health: one closed
/// row that says how long ago, and opens to each job.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../../format.dart';
import '../../widgets/settings_detail_row.dart';
import '../../widgets/settings_disclosure.dart';

const cleanUpTitle = 'Automatic clean-up';

class CleanUpFold extends StatelessWidget {
  const CleanUpFold({super.key, required this.sweeps});

  /// A sweep that has never run is simply absent; see `store/storage.rs`.
  final List<api.SweepStatus> sweeps;

  @override
  Widget build(BuildContext context) => sweeps.isEmpty
      ? const SettingsDetailRow(
          title: cleanUpTitle,
          detail: 'Nothing has run yet.',
        )
      : SettingsDisclosure(
          title: cleanUpTitle,
          summary: cleanUpSummary(sweeps),
          searchLabels: const {cleanUpTitle},
          children: [
            for (final sweep in sweeps)
              SettingsDetailRow(
                title: sweepLabel(sweep.name),
                detail: sweepSummary(sweep),
              ),
          ],
        );
}

/// How long ago the job that has waited longest ran. It never says "all": a job that has not run is not in the answer.
String cleanUpSummary(List<api.SweepStatus> sweeps, {DateTime? now}) {
  final oldest = sweeps
      .map((sweep) => sweep.lastRunAt)
      .reduce((a, b) => a < b ? a : b);
  final at = now ?? DateTime.now();
  final minutes = at
      .difference(DateTime.fromMillisecondsSinceEpoch(oldest))
      .inMinutes;
  if (minutes <= 60) return 'Last hour';
  final hours = (minutes / 60).ceil();
  return hours <= 24
      ? 'Within $hours hours'
      : 'Oldest run ${formatRelativeAgeMs(oldest, now: at)}';
}

/// A human label for a sweep's stable snake_case identifier. Falls back to
/// the raw name for one this client does not recognise yet, rather than
/// hiding it: a future sweep should still show up, just without a nice name.
String sweepLabel(String name) => switch (name) {
  'token' => 'Expired sessions',
  'attachments' => 'Orphaned attachments',
  'canvas_ops' => 'Canvas history',
  'message_retention' => 'Expired messages',
  'call_transcripts' => 'Expired call transcripts',
  'call_history' => 'Call history',
  'voice_sessions' => 'Call times',
  'screen_stamps' => 'Screen share pictures',
  'trial_accounts' => 'Guest accounts',
  'module_purges' => 'Deleted member data',
  'exports' => 'Old data exports',
  _ => name,
};

/// "2h ago, 12 files freed" - the time since the last run, and what that run
/// removed in the sweep's own unit.
String sweepSummary(api.SweepStatus sweep) {
  final ago = formatRelativeAgeMs(sweep.lastRunAt);
  final count = sweep.lastReclaimed;
  if (count <= 0) return '$ago, nothing to remove';
  final (one, many, done) = switch (sweep.name) {
    'attachments' => ('file', 'files', 'freed'),
    'canvas_ops' => ('row', 'rows', 'compacted'),
    'message_retention' => ('message', 'messages', 'deleted'),
    'call_transcripts' => ('transcript', 'transcripts', 'removed'),
    'token' || 'call_history' || 'voice_sessions' => ('row', 'rows', 'removed'),
    'screen_stamps' => ('picture', 'pictures', 'removed'),
    'trial_accounts' => ('account', 'accounts', 'removed'),
    'module_purges' => ('member', 'members', 'cleared'),
    'exports' => ('file', 'files', 'removed'),
    _ => ('item', 'items', 'removed'),
  };
  return '$ago, $count ${count == 1 ? one : many} $done';
}
