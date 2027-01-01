// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the host's bot found in the Discord server, and the start of the copy.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show Host, HostCounts, HostFiles, HostMove;
import 'package:slimm_design_system/design_system.dart';

import '../../../format.dart';
import '../../host/widgets/host_action.dart';
import '../../settings/widgets/settings_info_line.dart';
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../../settings/widgets/settings_value_row.dart';
import '../providers/move_server.dart';
import '../providers/move_step.dart';
import 'file_quality_row.dart';
import 'host_files.dart';
import 'move_step_heading.dart';

class HostBegin extends ConsumerStatefulWidget {
  const HostBegin(this.move, {super.key});

  /// The chosen server; see [Host.move].
  final HostMove move;

  @override
  ConsumerState<HostBegin> createState() => _HostBeginState();
}

class _HostBeginState extends ConsumerState<HostBegin> with HostActionState {
  static const _start = 'start the copy';
  static const _look = 'look again';
  static const _leave = 'remove our bot';

  bool _optimize = false;

  Future<void> _another() {
    ref.read(moveWayPickProvider.notifier).state = MoveWay.host;
    return ask(_leave, host.letGo);
  }

  @override
  Widget build(BuildContext context) {
    final move = widget.move;
    final optimize = move.canOptimizeFiles && _optimize;
    final counts = move.counts;
    final hidden = counts?.hiddenChannels ?? 0;
    // A second copy of the same server leaves what the Space is called by now.
    final isHere = ref.watch(
      discordImportProvider.select(
        (asked) => asked.valueOrNull?.copied?.guildName == move.server,
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionCard(
          topGap: AppSpacing.s16,
          children: [
            if (counts == null) const _Counting() else ..._facts(counts),
            SettingsInfoLine(
              isHere
                  ? 'This Space keeps its name and picture.'
                  : 'This Space uses the name and picture of ${move.server}.',
            ),
            if (hidden > 0)
              SettingsDetailRow(
                icon: AppIcons.restrictedChannel,
                title: hidden == 1
                    ? '1 private channel is hidden from our bot.'
                    : '${formatCount(hidden)} private channels are hidden '
                          'from our bot.',
                detail: 'Add our bot to them on Discord, or leave them there.',
                trailing: AppButton(
                  label: 'Look again',
                  size: AppButtonSize.sm,
                  busy: isRunning(_look),
                  onPressed: () => unawaited(ask(_look, host.look)),
                ),
                stackTrailingWhenNarrow: true,
                stackBelowWidth: 420,
              ),
          ],
        ),
        if (move.canOptimizeFiles)
          SettingsSectionCard(
            topGap: AppSpacing.s16,
            children: [
              FileQualityRow(
                optimize: _optimize,
                onChanged: (on) => setState(() => _optimize = on),
              ),
            ],
          ),
        if (move.hasTooManyFiles)
          HostFileChoice(move, optimizeFiles: optimize)
        else
          MoveStepButton(
            caption: 'You can close everything meanwhile.',
            button: AppButton(
              label: 'Start',
              variant: AppButtonVariant.primary,
              size: AppButtonSize.lg,
              full: true,
              busy: isRunning(_start),
              onPressed: () => unawaited(
                ask(
                  _start,
                  () => host.start(HostFiles.all, optimizeFiles: optimize),
                ),
              ),
            ),
          ),
        failureShown(),
        MoveStepWayOut(
          'Choose another server',
          onPressed: isBusy ? null : () => unawaited(_another()),
        ),
      ],
    );
  }

  static List<Widget> _facts(HostCounts counts) => [
    for (final (label, value) in [
      ('Messages', _count(counts.messages)),
      ('Channels', _count(counts.channels)),
      ('People', _count(counts.people)),
      (
        'Files',
        switch (counts.fileBytes) {
          final bytes? => 'about ${formatByteSize(bytes)}',
          null => null,
        },
      ),
      (
        'Time it takes',
        switch (counts.seconds) {
          final seconds? => roughTime(seconds),
          null => null,
        },
      ),
    ])
      SettingsValueRow(label: label, value: value ?? 'not known'),
  ];

  static String? _count(int? n) => n == null ? null : formatCount(n);
}

class _Counting extends StatelessWidget {
  const _Counting();

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return SettingsCardBlock(
      children: [
        Semantics(
          liveRegion: true,
          child: Text(
            'Counting messages and files. You can start already.',
            style: AppText.ui.copyWith(color: tokens.textSecondary),
          ),
        ),
      ],
    );
  }
}
