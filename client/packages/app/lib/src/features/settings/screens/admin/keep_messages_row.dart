// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How long messages are kept, on the Messages and files page and in the
/// first-run admin setup.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../../format.dart' show monthShort;
import '../../../../providers/admin_providers.dart';
import '../../../../providers/providers.dart';
import '../../../../widgets/confirm_dialog.dart';
import '../../widgets/optimistic_setting_row.dart';
import '../../widgets/settings_select_row.dart';

/// How long messages are kept, longest first. `0` is forever, the default and
/// what every deployment keeps until an admin sets one.
const _retentionDayOptions = <(String, int)>[
  ('Forever', 0),
  ('1 year', 365),
  ('90 days', 90),
  ('30 days', 30),
];

/// The presets, with a window set elsewhere in its place among them.
List<(String, int)> _optionsWith(int? days) {
  if (days == null || _retentionDayOptions.any((o) => o.$2 == days)) {
    return _retentionDayOptions;
  }
  final (kept, limited) = (
    _retentionDayOptions.first,
    [..._retentionDayOptions.skip(1), ('$days days', days)]
      ..sort((a, b) => b.$2.compareTo(a.$2)),
  );
  return [kept, ...limited];
}

/// Whether moving the window from [from] to [to] starts pruning, or prunes
/// further back than before; loosening it deletes nothing.
bool retentionDeletesHistory({required int from, required int to}) =>
    to > 0 && (from <= 0 || to < from);

/// The date before which a [days]-day window prunes: `30 Dec 2025`.
String retentionCutoff(int days) {
  final at = DateTime.now().subtract(Duration(days: days));
  return '${at.day} ${monthShort(at)} ${at.year}';
}

/// The confirmation's body: how many messages go, and when. The sweep runs
/// every few hours, so nothing is deleted the instant this is saved.
String retentionConfirmMessage(int days, int? count) {
  const when =
      'within the next few hours, for everyone. This cannot be undone.';
  if (count == null) {
    return 'Messages and attachments from before ${retentionCutoff(days)} '
        'are deleted $when';
  }
  if (count == 0) {
    return 'No messages are older than $days days yet. From now on, messages '
        'are deleted once they are $days days old.';
  }
  final noun = count == 1 ? 'message' : 'messages';
  return '$count $noun from before ${retentionCutoff(days)}, and their '
      'attachments, will be deleted $when';
}

/// The message retention window. The sweep behind it is a soft delete that
/// mostly frees attachments; see `message_retention.rs`.
class KeepMessagesRow extends StatelessWidget {
  const KeepMessagesRow({super.key});

  @override
  Widget build(BuildContext context) => OptimisticSettingRow<int, int>(
    source: spaceRetentionProvider,
    read: (served) => served,
    write: (container, _, days) async {
      await container.read(apiProvider).setSpaceMessageRetentionDays(days);
    },
    whatFailed: 'change the message retention window',
    loadError: 'Could not load how long messages are kept.',
    loading: _row(context, null, null),
    row: (days, onChanged) => _row(context, days, onChanged),
  );

  Widget _row(BuildContext context, int? days, ValueChanged<int>? onChanged) =>
      SettingsSelectRow<int>(
        label: 'Keep messages',
        description: days == null || days <= 0
            ? null
            : 'Deletes messages from before ${retentionCutoff(days)}.',
        value: days,
        unknownLabel: '',
        choices: [
          for (final (label, value) in _optionsWith(days))
            SettingsChoice(value: value, label: label),
        ],
        enabled: onChanged != null,
        onChanged: (next) => unawaited(
          _confirmThen(context, from: days!, to: next, then: onChanged),
        ),
      );

  Future<void> _confirmThen(
    BuildContext context, {
    required int from,
    required int to,
    required ValueChanged<int>? then,
  }) async {
    if (retentionDeletesHistory(from: from, to: to)) {
      final container = ProviderScope.containerOf(context, listen: false);
      final count = await _previewCount(container, to);
      if (!context.mounted) return;
      final isConfirmed = await confirmDangerousAction(
        context,
        title: 'Delete messages older than $to days?',
        message: retentionConfirmMessage(to, count),
        confirmLabel: count == 0 ? 'Set to $to days' : 'Delete old messages',
      );
      if (!isConfirmed || !context.mounted) return;
    }
    then?.call(to);
  }

  /// Null when the count could not be read; the dialog still warns, without it.
  Future<int?> _previewCount(ProviderContainer container, int days) async {
    try {
      return await container
          .read(apiProvider)
          .previewSpaceMessageRetention(days);
    } on api.ApiException catch (error, stack) {
      api.reportFailure(
        api.LogTag.ui,
        'preview how many messages the retention change removes',
        error,
        stack,
      );
      return null;
    }
  }
}
