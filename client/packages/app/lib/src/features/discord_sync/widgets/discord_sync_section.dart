// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Discord sync" in the Space settings. The owner of the Space begins
/// it and decides on channels; administrators see it, pause it and stop it.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../action_labels.dart';
import '../../../api_failure.dart';
import '../../../format.dart';
import '../../../providers/admin_providers.dart';
import '../../../widgets/confirm_dialog.dart';
import '../../../widgets/run_guarded.dart';
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_info_line.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/discord_sync.dart';
import 'discord_sync_channels.dart';
import 'discord_sync_start.dart';

/// Nothing at all for whoever has no part in it.
class DiscordSyncSection extends ConsumerWidget {
  const DiscordSyncSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(discordSyncShownProvider)) return const SizedBox.shrink();
    final status = ref.watch(discordSyncProvider).valueOrNull;
    if (status == null) return const SizedBox.shrink();
    return _Section(
      status,
      isOwner: ref.watch(roleLadderProvider.select((l) => l.isOwner)),
    );
  }
}

class _Section extends ConsumerStatefulWidget {
  const _Section(this.status, {required this.isOwner});

  final api.DiscordLinkStatus status;
  final bool isOwner;

  @override
  ConsumerState<_Section> createState() => _SectionState();
}

class _SectionState extends ConsumerState<_Section>
    with GuardedActionState<_Section> {
  /// The action that is on its way.
  String? _busy;

  DiscordSyncActions get _actions => ref.read(discordSyncActionsProvider);

  Future<void> _run(String what, Future<void> Function() action) async {
    if (_busy != null) return;
    setState(() => _busy = what);
    await guard(whatFailed: what, action: action);
    if (mounted) setState(() => _busy = null);
  }

  Future<void> _stop(api.DiscordLink link) async {
    final actions = _actions;
    final undone = link.undone;
    final answer = await confirmDangerousActionOr(
      context,
      title: 'Stop Discord sync?',
      confirmLabel: undone > 0 ? 'Stop, keep messages' : 'Stop sync',
      live: (_) => (
        message: undone > 0
            ? '${_countOf(undone, 'message')} still to be deleted. Delete them first?'
            : 'New messages no longer arrive. Every message stays.',
        otherLabel: undone > 0 ? 'Delete them, then stop' : null,
        canConfirm: true,
      ),
    );
    if (answer == ConfirmAnswer.cancel || !mounted) return;
    final held = undone == 0
        ? null
        : answer == ConfirmAnswer.other
        ? api.DiscordLinkHeld.carryOut
        : api.DiscordLinkHeld.drop;
    await _run('stop', () => actions.stop(held: held));
  }

  @override
  Widget build(BuildContext context) {
    final link = widget.status.link;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionCard(
          title: ActionLabels.keepUpWithDiscord,
          description: 'New messages from Discord appear here automatically.',
          children: [
            ..._rows(link),
            if (actionError case final error?)
              SettingsCardBlock(
                children: [
                  AppErrorState(message: error, onDismiss: clearActionError),
                ],
              ),
            const SettingsInfoLine('Only replies are sent back to Discord.'),
          ],
        ),
        if (_isOwnersTurn(link))
          DiscordSyncAgreement(link!, isHosted: widget.status.isHosted),
      ],
    );
  }

  /// The card below then has every button there is.
  bool _isOwnersTurn(api.DiscordLink? link) =>
      widget.isOwner && link?.state == api.DiscordLinkState.waiting;

  List<Widget> _rows(api.DiscordLink? link) {
    final isOver = link == null || link.state == api.DiscordLinkState.ended;
    final held = [
      if (link != null && link.heldFromDiscord > 0)
        _held(link.heldFromDiscord, fromDiscord: true),
      if (link != null && link.heldToDiscord > 0)
        _held(link.heldToDiscord, fromDiscord: false),
    ];
    return [
      // The server begins nothing new before the held deletes are answered.
      if (isOver) _over(link, canStart: held.isEmpty) else _going(link),
      ...held,
      if (widget.isOwner &&
          !isOver &&
          !_isOwnersTurn(link) &&
          link.channels.isNotEmpty)
        DiscordSyncChannels(link.channels),
    ];
  }

  Widget _over(api.DiscordLink? link, {required bool canStart}) =>
      SettingsDetailRow(
        leading: const SettingsBrandTile(BrandService.discord),
        title: link == null ? 'Not started' : 'Stopped',
        detail: link?.guildName,
        error: _sentence(link?.problem),
        trailing: canStart
            ? AppButton(
                label: 'Start',
                semanticLabel: 'Start Discord sync',
                size: AppButtonSize.sm,
                variant: AppButtonVariant.primary,
                onPressed: () => unawaited(
                  showDiscordSyncStart(
                    context,
                    isHosted: widget.status.isHosted,
                  ),
                ),
              )
            : null,
      );

  Widget _going(api.DiscordLink link) {
    final last = link.lastMessageAt;
    return SettingsDetailRow(
      leading: const SettingsBrandTile(BrandService.discord),
      title: discordSyncWords(link),
      detail: [
        ?link.guildName,
        if (last != null && link.state == api.DiscordLinkState.running)
          'last message ${formatRelativeAgeMs(last)}',
      ].join(' - '),
      error: _sentence(link.problem),
      stackTrailingWhenNarrow: true,
      stackBelowWidth: 420,
      trailing: link.isEnding || _isOwnersTurn(link) ? null : _buttons(link),
    );
  }

  Widget _buttons(api.DiscordLink link) {
    const pause = 'pause';
    const run = 'start';
    return Wrap(
      spacing: AppSpacing.s8,
      runSpacing: AppSpacing.s8,
      children: [
        if (link.state == api.DiscordLinkState.running)
          AppButton(
            label: 'Pause',
            size: AppButtonSize.sm,
            busy: _busy == pause,
            onPressed: () => unawaited(_run(pause, _actions.pause)),
          )
        else if (link.state != api.DiscordLinkState.waiting && widget.isOwner)
          AppButton(
            label: 'Start',
            size: AppButtonSize.sm,
            variant: AppButtonVariant.primary,
            busy: _busy == run,
            onPressed: () => unawaited(_run(run, _actions.run)),
          ),
        AppButton(
          label: 'Stop sync...',
          size: AppButtonSize.sm,
          variant: AppButtonVariant.ghost,
          disabled: _busy != null,
          onPressed: () => unawaited(_stop(link)),
        ),
      ],
    );
  }

  Widget _held(int count, {required bool fromDiscord}) {
    AppButton answer(
      String label,
      AppButtonVariant variant,
      api.DiscordLinkHeld held,
    ) => AppButton(
      label: label,
      size: AppButtonSize.sm,
      variant: variant,
      busy: _busy == label,
      onPressed: () => unawaited(
        _run(
          label,
          () => _actions.decideDeletes(held, fromDiscord: fromDiscord),
        ),
      ),
    );
    return SettingsDetailRow(
      icon: AppIcons.delete,
      title:
          '${_countOf(count, 'message')} ${count == 1 ? 'was' : 'were'} '
          'deleted ${fromDiscord ? 'on Discord' : 'here'}',
      detail: 'Delete them ${fromDiscord ? 'here' : 'on Discord'} too?',
      stackTrailingWhenNarrow: true,
      stackBelowWidth: 460,
      trailing: Wrap(
        spacing: AppSpacing.s8,
        runSpacing: AppSpacing.s8,
        children: [
          answer(
            'Keep them',
            AppButtonVariant.secondary,
            api.DiscordLinkHeld.drop,
          ),
          answer(
            'Delete them',
            AppButtonVariant.danger,
            api.DiscordLinkHeld.carryOut,
          ),
        ],
      ),
    );
  }

  static String? _sentence(String? problem) =>
      problem == null ? null : sentenceCase(problem);
}

String _countOf(int count, String what) =>
    '${formatCount(count)} $what${count == 1 ? '' : 's'}';

/// The state in one line.
String discordSyncWords(api.DiscordLink link) => switch (link.state) {
  _ when link.isEnding => 'Stopping',
  api.DiscordLinkState.waiting => 'Waiting for approval on Discord',
  api.DiscordLinkState.ready => 'Approved on Discord',
  api.DiscordLinkState.paused => 'Paused',
  api.DiscordLinkState.ended => 'Stopped',
  api.DiscordLinkState.running when !link.isReachable =>
    "Discord can't be reached",
  api.DiscordLinkState.running when link.catchingUp > 0 =>
    'Catching up: ${_countOf(link.catchingUp, 'channel')} left',
  api.DiscordLinkState.running => link.isLive ? 'Up to date' : 'Catching up',
};
