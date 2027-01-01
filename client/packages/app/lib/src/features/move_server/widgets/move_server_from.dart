// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The steps with a bot of the owner's own or an export of Slack, for a first
/// copy and for another one.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_disclosure.dart';
import '../../settings/widgets/settings_info_line.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/move_step.dart';
import '../providers/slack_upload.dart';
import 'move_server_again.dart';
import 'move_server_begin.dart';
import 'move_server_section.dart';
import 'move_ways.dart';
import 'slack_begin.dart';

/// What to do for [way], the first time.
class MoveServerFrom extends ConsumerWidget {
  const MoveServerFrom(this.way, {super.key, required this.isOnlyWay});

  final MoveWay way;

  /// Nothing else to choose, so no way back to the question.
  final bool isOnlyWay;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (way == MoveWay.slack) ...const [
        SlackBegin(isAgain: false),
        SlackContents(),
      ] else ...const [MoveServerBegin(), MoveServerContents()],
      const _SlackNeedsUpdate(),
      if (!isOnlyWay)
        _AnotherPlace(
          way,
          onPressed: () => ref.read(moveWayPickProvider.notifier).state = null,
        ),
    ],
  );
}

/// Another copy the way of the last one, below what is here.
class MoveServerAgain extends ConsumerStatefulWidget {
  const MoveServerAgain(
    this.way, {
    super.key,
    this.lastBot,
    this.isFolded = false,
  });

  final MoveWay way;
  final String? lastBot;

  /// Behind one row, once a finished copy is what the page is about.
  final bool isFolded;

  @override
  ConsumerState<MoveServerAgain> createState() => _MoveServerAgainState();
}

class _MoveServerAgainState extends ConsumerState<MoveServerAgain> {
  bool _isAsking = false;

  void _pick(MoveWay way) => ref.read(moveWayPickProvider.notifier).state = way;

  @override
  Widget build(BuildContext context) {
    final ways = ref.watch(moveWaysProvider);
    final isFolded = widget.isFolded;
    if (_isAsking) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SettingsSectionHeader(whereIsYourGroup),
          MoveWays(ways: ways, onPick: _pick, topGap: 0),
        ],
      );
    }
    final steps = [
      switch (widget.way) {
        MoveWay.host when ways.contains(MoveWay.host) => _HostAgain(
          isFolded: isFolded,
          onPressed: () => _pick(MoveWay.host),
        ),
        MoveWay.host => OwnBotAgain(isFolded: isFolded),
        MoveWay.ownBot => MoveServerBegin(
          lastBot: widget.lastBot,
          isFolded: isFolded,
        ),
        MoveWay.slack => SlackBegin(isAgain: true, isFolded: isFolded),
      },
      _SlackNeedsUpdate(isFolded: isFolded),
      if (ways.any((way) => way != widget.way))
        _AnotherPlace(
          widget.way,
          isFolded: isFolded,
          onPressed: () => setState(() => _isAsking = true),
        ),
    ];
    if (!isFolded) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: steps,
      );
    }
    return SettingsSectionCard(
      children: [
        SettingsDisclosure(
          title: copyAgain,
          toggleKey: const Key('copy-again'),
          searchLabels: const {
            whereIsYourGroup,
            discordBotTitle,
            slackExportTitle,
          },
          children: steps,
        ),
      ],
    );
  }
}

class _HostAgain extends StatelessWidget {
  const _HostAgain({required this.isFolded, required this.onPressed});

  final bool isFolded;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => MoveServerSection(
    isFolded: isFolded,
    title: copyAgain,
    description: 'Brings what is new and fills what is missing.',
    children: [
      SettingsActionRow(
        message: 'Our bot comes back for it and leaves again.',
        action: AppButton(
          label: 'Choose the server',
          size: AppButtonSize.sm,
          onPressed: onPressed,
        ),
      ),
    ],
  );
}

class _SlackNeedsUpdate extends ConsumerWidget {
  const _SlackNeedsUpdate({this.isFolded = false});

  final bool isFolded;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      ref.watch(slackNeedsUpdateProvider)
      ? MoveServerSection(
          isFolded: isFolded,
          children: const [
            SettingsInfoLine('Update your server to move from Slack.'),
          ],
        )
      : const SizedBox.shrink();
}

class _AnotherPlace extends StatelessWidget {
  const _AnotherPlace(
    this.way, {
    required this.onPressed,
    this.isFolded = false,
  });

  final bool isFolded;
  final MoveWay way;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => MoveServerSection(
    isFolded: isFolded,
    children: [
      SettingsActionRow(
        message: 'Not coming from ${way.origin.label}?',
        action: AppButton(
          label: 'Choose another place',
          size: AppButtonSize.sm,
          onPressed: onPressed,
        ),
      ),
    ],
  );
}
