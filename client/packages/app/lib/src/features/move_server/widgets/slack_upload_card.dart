// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An export on its way to the server, and the server reading it.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../format.dart';
import '../../../widgets/run_guarded.dart';
import '../../settings/widgets/settings_info_line.dart';
import '../../settings/widgets/settings_meter_row.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/move_server.dart';
import '../providers/slack_upload.dart';

class SlackUploadCard extends ConsumerStatefulWidget {
  const SlackUploadCard(this.import, this.export, {super.key});

  final api.DiscordImport import;
  final api.SlackExport export;

  @override
  ConsumerState<SlackUploadCard> createState() => _SlackUploadCardState();
}

class _SlackUploadCardState extends ConsumerState<SlackUploadCard>
    with GuardedActionState<SlackUploadCard> {
  bool _busy = false;
  String? _otherFile;

  Future<void> _cancel() async {
    final upload = ref.read(slackUploadProvider.notifier);
    final actions = ref.read(moveServerActionsProvider);
    setState(() => _busy = true);
    await guard(
      whatFailed: 'cancel the copy',
      action: () async {
        upload.stop();
        await actions.cancel();
      },
    );
    if (mounted) setState(() => _busy = false);
  }

  /// The same file once more, whose rest is sent.
  Future<void> _goOn() async {
    final pick = ref.read(slackFilePickerProvider);
    final upload = ref.read(slackUploadProvider.notifier);
    setState(() {
      _busy = true;
      _otherFile = null;
    });
    SlackFile? file;
    await guard(
      whatFailed: 'open the export',
      action: () async => file = await pick(),
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      final chosen = file;
      if (chosen == null) return;
      if (chosen.size == widget.export.size) {
        upload.goOn(widget.import, chosen);
      } else {
        _otherFile =
            'That is another file. Choose ${widget.export.fileName}, or '
            'cancel and begin again.';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final export = widget.export;
    if (export.isWhole) return _reading(export);
    final upload = ref.watch(slackUploadProvider);
    final mine = upload?.importId == widget.import.id ? upload : null;
    final isSending = mine != null && mine.failure == null;
    final sent = mine?.sent ?? export.received;
    final share = export.size == 0 ? 0.0 : sent / export.size;
    return SettingsSectionCard(
      title: isSending ? 'Sending the export' : 'The export is not all here',
      children: [
        SettingsMeterRow(
          label: export.fileName,
          value: formatByteSize(sent),
          of: 'of ${formatByteSize(export.size)}',
          fraction: share.clamp(0, 1),
        ),
        if (mine?.isWaiting ?? false)
          Semantics(
            liveRegion: true,
            child: const SettingsInfoLine(
              'No connection right now. It resumes automatically, from the same '
              'place.',
              warn: true,
            ),
          ),
        SettingsCardBlock(
          gap: AppSpacing.s12,
          children: [
            Wrap(
              spacing: AppSpacing.s8,
              runSpacing: AppSpacing.s8,
              children: [
                if (!isSending)
                  AppButton(
                    label: 'Choose the file again',
                    variant: AppButtonVariant.primary,
                    busy: _busy,
                    onPressed: () => unawaited(_goOn()),
                  ),
                _cancelButton(),
              ],
            ),
            for (final error in [
              mine?.failure,
              _otherFile,
              actionError,
            ].nonNulls)
              AppErrorState(message: error),
          ],
        ),
        SettingsInfoLine(
          isSending
              ? 'Keep slim-m open until it is sent. You can use it meanwhile.'
              : 'Only the rest is sent. It waits here for 7 days.',
        ),
      ],
    );
  }

  Widget _cancelButton() => AppButton(
    label: 'Cancel',
    variant: AppButtonVariant.ghost,
    disabled: _busy,
    onPressed: () => unawaited(_cancel()),
  );

  Widget _reading(api.SlackExport export) => SettingsSectionCard(
    title: 'Reading the export',
    children: [
      SettingsMeterRow(
        label: export.fileName,
        value: '${((export.read ?? 0) * 100).round()}%',
        fraction: export.read ?? 0,
      ),
      SettingsCardBlock(
        gap: AppSpacing.s12,
        children: [
          Align(alignment: Alignment.centerLeft, child: _cancelButton()),
          if (actionError case final error?)
            AppErrorState(message: error, onDismiss: clearActionError),
        ],
      ),
      const SettingsInfoLine(
        'You can close this. Next you see what the export holds, before '
        'anything is copied.',
      ),
    ],
  );
}
