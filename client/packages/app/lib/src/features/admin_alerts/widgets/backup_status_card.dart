// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The nightly backup's last verified time in Storage, or why there is none,
/// what the run noted about the live data, and whether encryption at rest
/// waits for room on the backup disk.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../format.dart';
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_section_header.dart';

class BackupStatusCard extends StatelessWidget {
  const BackupStatusCard({super.key, required this.backup, this.now});

  final api.SpaceBackupStatus backup;
  final DateTime? now;

  @override
  Widget build(BuildContext context) {
    final line = backupLine(backup, now: now);
    final paused = backup.sealingPaused;
    return SettingsSectionCard(
      title: 'Backups',
      children: [
        SettingsDetailRow(
          key: const Key('backup-status-row'),
          icon: AppIcons.storage,
          title: 'Last verified backup',
          detail: line.detail,
          badge: line.warn
              ? const _NeedsAttention('backup-status-warning')
              : null,
        ),
        if (backup.warnings.isNotEmpty)
          SettingsDetailRow(
            key: const Key('backup-notes-row'),
            icon: AppIcons.warning,
            title: 'Backup notes',
            detail: backupNotes(backup.warnings),
          ),
        if (paused != null)
          SettingsDetailRow(
            key: const Key('backup-sealing-paused-row'),
            icon: AppIcons.shieldOff,
            title: 'Encryption at rest paused',
            detail: sealingPausedLine(paused),
            badge: const _NeedsAttention('backup-sealing-paused-warning'),
          ),
      ],
    );
  }
}

class _NeedsAttention extends StatelessWidget {
  const _NeedsAttention(this.keyName);

  final String keyName;

  @override
  Widget build(BuildContext context) => AppBadge(
    key: Key(keyName),
    variant: AppBadgeVariant.warn,
    label: 'Needs attention',
  );
}

/// What the run noted, each as its own sentence.
String backupNotes(List<String> warnings) =>
    warnings.map((note) => _sentence(_capitalized(note))).join(' ');

/// Why encryption at rest waits, in sizes an operator reads at a glance.
String sealingPausedLine(api.BackupSealingPaused paused) =>
    'The backup disk has ${formatByteSize(paused.freeBytes)} free and needs '
    '${formatByteSize(paused.neededBytes)}. Media stays unencrypted until '
    'there is room.';

/// What the row says, and whether it deserves the warning badge.
({String detail, bool warn}) backupLine(
  api.SpaceBackupStatus backup, {
  DateTime? now,
}) {
  final verified = backup.verifiedAt == null
      ? null
      : '${formatRelativeAgeMs(backup.verifiedAt!, now: now)}'
            '${backup.verifiedBytes == null ? '' : ', ${formatByteSize(backup.verifiedBytes!)}'}';
  switch (backup.state) {
    case api.BackupState.notConfigured:
      return (detail: 'Not set up', warn: false);
    case api.BackupState.never:
      return (detail: 'Never', warn: false);
    case api.BackupState.unreadable:
      return (detail: 'The backup status cannot be read.', warn: true);
    case api.BackupState.failed:
      final error = backup.error?.isNotEmpty == true
          ? backup.error!
          : 'The last run failed.';
      return (
        detail: verified == null
            ? _sentence(error)
            : '${_sentence(error)} Last verified $verified.',
        warn: true,
      );
    case api.BackupState.verified:
      final text = verified ?? 'Never';
      return (
        detail: backup.stale ? '$text. Older than 48 hours.' : text,
        warn: backup.stale,
      );
  }
}

/// A runner's raw error, closed as a sentence so the next one does not run into it.
String _sentence(String text) =>
    RegExp(r'[.!?]$').hasMatch(text) ? text : '$text.';

String _capitalized(String text) =>
    text.isEmpty ? text : text[0].toUpperCase() + text.substring(1);
