// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the server turns into text and how long it keeps it (decision 0113),
/// on the Calls page: one closed row where the server has no listener, and
/// nothing where it can have none.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../../preset_options.dart';
import '../../../../widgets/confirm_dialog.dart';
import '../../../../widgets/load_error_block.dart';
import '../../../../widgets/name_sheet.dart';
import '../../providers/listener_offered.dart';
import '../../providers/settings_actions.dart';
import '../../providers/space_settings.dart';
import '../../widgets/optimistic_setting_row.dart';
import '../../widgets/settings_disclosure.dart';
import '../../widgets/settings_hairline.dart';
import '../../widgets/settings_search.dart';
import '../../widgets/settings_section_header.dart';
import '../../widgets/settings_segmented_row.dart';
import '../../widgets/settings_select_row.dart';
import '../../widgets/settings_toggle_row.dart';
import '../../widgets/space_setting_switch_row.dart';
import 'keep_messages_row.dart' show retentionDeletesHistory;

const _title = 'Transcripts';

const _listenerMissing =
    'Needs the call listener, which this server is not running.';

const _modes = <(String, CallTranscriptionMode)>[
  ('Off', CallTranscriptionMode.off),
  ('When someone asks', CallTranscriptionMode.onRequest),
  ('Always', CallTranscriptionMode.always),
];

const _retentionPresets = <(String, int)>[
  ('Forever', 0),
  ('7 days', 7),
  ('30 days', 30),
  ('90 days', 90),
];

/// The server's own ceiling for a wake phrase.
const _maxPhraseChars = 40;

String _modeNote(CallTranscriptionMode mode) => switch (mode) {
  CallTranscriptionMode.off =>
    'Kept with the call, for members who may view them.',
  CallTranscriptionMode.onRequest =>
    'Runs only while everyone in the call agrees.',
  CallTranscriptionMode.always =>
    'Every call is transcribed, and everyone sees it.',
};

class TranscriptsCard extends ConsumerWidget {
  const TranscriptsCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(listenerLeftOutProvider)) return const SizedBox.shrink();
    final settings = ref.watch(spaceSettingsProvider);
    final served = settings.valueOrNull;
    final hasCalls = served?.callTranscriptionAvailable ?? true;
    final hasMessages = served?.transcribeVoiceMessagesAvailable ?? true;
    final isMissing = !hasCalls && !hasMessages;
    final rows = [
      if (settings.hasError && served == null)
        LoadErrorBlock(
          message: 'Could not load these settings.',
          onRetry: () => ref.invalidate(spaceSettingsProvider),
        )
      else ...[
        _ModeRow(
          isAvailable: hasCalls,
          note: hasCalls || isMissing ? null : _listenerMissing,
        ),
        const _RetentionRow(),
        SpaceSettingSwitchRow(
          label: 'Transcribe voice messages',
          description: hasMessages || isMissing ? null : _listenerMissing,
          isAvailable: hasMessages,
          whatFailed: 'change voice message transcripts',
          read: (settings) => settings.transcribeVoiceMessages,
          update: (on) => SpaceSettingsUpdate(transcribeVoiceMessages: on),
        ),
        if (served != null) _VoiceCommandsRows(served),
      ],
    ];
    // Nothing in it works then, but what is still on can be switched off.
    if (isMissing) {
      return SettingsSectionCard(
        children: [
          SettingsDisclosure(
            title: _title,
            detail: _listenerMissing,
            searchLabels: const {
              _title,
              'Call transcripts',
              'Keep transcripts',
              'Transcribe voice messages',
              'Voice commands',
              'Wake phrase',
            },
            children: rows,
          ),
        ],
      );
    }
    return SettingsSectionCard(title: _title, children: rows);
  }
}

class _ModeRow extends StatelessWidget {
  const _ModeRow({required this.isAvailable, required this.note});

  final bool isAvailable;

  /// Said in place of what the chosen mode does.
  final String? note;

  @override
  Widget build(BuildContext context) =>
      OptimisticSettingRow<SpaceSettings, CallTranscriptionMode>(
        source: spaceSettingsProvider,
        read: (settings) => settings.callTranscription,
        write: (container, _, mode) => container
            .read(settingsActionsProvider)
            .setSpaceSettings(SpaceSettingsUpdate(callTranscription: mode)),
        whatFailed: 'change call transcripts',
        loading: _row(null, null),
        row: _row,
      );

  Widget _row(
    CallTranscriptionMode? mode,
    ValueChanged<CallTranscriptionMode>? onChanged,
  ) => SettingsSegmentedRow<CallTranscriptionMode?>(
    label: 'Call transcripts',
    description: note ?? (mode == null ? null : _modeNote(mode)),
    value: mode,
    choices: [
      for (final (label, value) in _modes)
        SettingsChoice(
          value: value,
          label: label,
          disabledReason: isAvailable ? null : _listenerMissing,
        ),
    ],
    onChanged: (next) => onChanged?.call(next!),
  );
}

class _RetentionRow extends StatelessWidget {
  const _RetentionRow();

  @override
  Widget build(BuildContext context) =>
      OptimisticSettingRow<SpaceSettings, int>(
        source: spaceSettingsProvider,
        read: (settings) => settings.callTranscriptRetentionDays ?? 0,
        write: (container, _, days) => container
            .read(settingsActionsProvider)
            .setSpaceSettings(
              SpaceSettingsUpdate(callTranscriptRetentionDays: days),
            ),
        whatFailed: 'change how long transcripts are kept',
        row: (days, onChanged) => SettingsSelectRow<int>(
          label: 'Keep transcripts',
          value: days,
          choices: [
            for (final (label, value) in presetsIncluding(
              _retentionPresets,
              days,
              (d) => '$d days',
            ))
              SettingsChoice(value: value, label: label),
          ],
          enabled: onChanged != null,
          onChanged: (next) => unawaited(
            _confirmThen(context, from: days, to: next, then: onChanged),
          ),
        ),
      );

  Future<void> _confirmThen(
    BuildContext context, {
    required int from,
    required int to,
    required ValueChanged<int>? then,
  }) async {
    if (retentionDeletesHistory(from: from, to: to)) {
      final isConfirmed = await confirmDangerousAction(
        context,
        title: 'Delete call transcripts older than $to days?',
        message:
            'They are deleted within the next few hours, for everyone. '
            'This cannot be undone.',
        confirmLabel: 'Delete old call transcripts',
      );
      if (!isConfirmed || !context.mounted) return;
    }
    then?.call(to);
  }
}

/// Spoken marks: off by default, and only while calls are transcribed.
class _VoiceCommandsRows extends StatelessWidget {
  const _VoiceCommandsRows(this.served);

  final SpaceSettings served;

  bool get _isPossible =>
      served.callTranscriptionAvailable &&
      served.callTranscription != CallTranscriptionMode.off;

  @override
  Widget build(BuildContext context) {
    final phrase = served.voiceCommandPhrase;
    return OptimisticSettingRow<SpaceSettings, bool>(
      source: spaceSettingsProvider,
      read: (settings) => settings.voiceCommands,
      write: (container, _, on) => container
          .read(settingsActionsProvider)
          .setSpaceSettings(SpaceSettingsUpdate(voiceCommands: on)),
      whatFailed: 'change voice commands',
      row: (isOn, onChanged) => SettingsRowGroup(
        children: [
          SettingsToggleRow(
            label: 'Voice commands',
            description:
                'After "$phrase": mark, clip, note, pause, play, kick or timeout.',
            semanticLabel: 'Voice commands',
            value: isOn,
            onChanged: _isPossible || isOn ? onChanged : null,
          ),
          if (!_isPossible)
            const SettingsSubRow(label: 'Needs call transcripts turned on.')
          else if (isOn)
            _WakePhraseRow(phrase),
        ],
      ),
    );
  }
}

/// States the phrase and opens a sheet to change it.
class _WakePhraseRow extends StatelessWidget {
  const _WakePhraseRow(this.phrase);

  final String phrase;

  static const _label = 'Wake phrase';

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return SettingsHighlightTarget(
      label: _label,
      child: SettingsSubRow(
        label: _label,
        semanticLabel: '$_label, currently $phrase',
        onTap: () => unawaited(_edit(context)),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: AppSpacing.s8,
          children: [
            Flexible(
              child: Text(
                phrase,
                overflow: TextOverflow.ellipsis,
                style: AppText.ui.copyWith(color: tokens.textPrimary),
              ),
            ),
            Icon(
              AppIcons.chevronRight,
              size: AppSizes.icon16,
              color: tokens.textSecondary,
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _edit(BuildContext context) => showNameSheet(
    context,
    title: _label,
    caption: '2 to 4 words.',
    fieldLabel: _label,
    initial: phrase,
    maxChars: _maxPhraseChars,
    saveLabel: 'Save phrase',
    whatFailed: 'save the wake phrase',
    onSave: (container, typed) async {
      await container
          .read(settingsActionsProvider)
          .setSpaceSettings(SpaceSettingsUpdate(voiceCommandPhrase: typed));
      container.invalidate(spaceSettingsProvider);
    },
  );
}
