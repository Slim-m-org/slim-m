// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Letting the host's bot into a Discord server: through Discord, or through a
/// link for the server's owner.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' show Host, HostServer, HostTripFor;
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/server_info.dart';
import '../../../routing/routes.dart';
import '../../host/providers/host_words.dart';
import '../../host/widgets/host_action.dart';
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/move_step.dart';
import 'host_ask_link.dart';
import 'move_step_heading.dart';

class HostBring extends ConsumerStatefulWidget {
  const HostBring(this.known, {super.key});

  final Host known;

  @override
  ConsumerState<HostBring> createState() => _HostBringState();
}

class _HostBringState extends ConsumerState<HostBring> with HostActionState {
  static const _makeLink = 'make the link';
  static const _choose = 'choose that server';

  @override
  Widget build(BuildContext context) {
    final known = widget.known;
    final space =
        ref.watch(serverInfoProvider).valueOrNull?.displayName ?? 'your Space';
    final trip = known.trip;
    final said = trip != null && trip.purpose == HostTripFor.bring
        ? tripWords(trip.end)
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (said != null)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.s16),
            child: AppCallout(child: Text(said)),
          ),
        _BotCard(name: known.botName ?? 'Our bot', space: space),
        if (known.servers.isNotEmpty)
          _Servers(
            known.servers,
            isBusy: isBusy,
            onChoose: (server) =>
                unawaited(ask(_choose, () => host.choose(server))),
          ),
        MoveStepButton(
          caption: 'You choose the server there. Then you are back here.',
          button: AppButton(
            label: 'Continue on Discord',
            trailingIcon: AppIcons.externalLink,
            variant: AppButtonVariant.primary,
            size: AppButtonSize.lg,
            full: true,
            busy: isRunning(HostActionState.toDiscord),
            onPressed: () => unawaited(goToDiscord(HostTripFor.bring)),
          ),
        ),
        failureShown(),
        if (known.ask case final link?) HostBringLink(link),
        SettingsSectionCard(
          topGap: AppSpacing.s20,
          children: [
            if (known.ask == null)
              SettingsDetailRow(
                icon: AppIcons.send,
                title: 'Not your server?',
                detail: 'Send its owner an approval link.',
                trailing: const Icon(
                  AppIcons.chevronRight,
                  size: AppSizes.icon16,
                ),
                onTap: () => unawaited(ask(_makeLink, host.askOwner)),
              ),
            if (ref.watch(moveWaysProvider).contains(MoveWay.ownBot))
              SettingsDetailRow(
                icon: AppIcons.botAction,
                title: 'Use a bot of your own',
                trailing: const Icon(
                  AppIcons.chevronRight,
                  size: AppSizes.icon16,
                ),
                onTap: () => ref.read(moveWayPickProvider.notifier).state =
                    MoveWay.ownBot,
              ),
          ],
        ),
        MoveStepWayOut(
          'Do this later',
          onPressed: () => context.go(Routes.channels),
        ),
      ],
    );
  }
}

class _BotCard extends StatelessWidget {
  const _BotCard({required this.name, required this.space});

  final String name;
  final String space;

  @override
  Widget build(BuildContext context) => SettingsSectionCard(
    topGap: AppSpacing.s16,
    children: [
      SettingsDetailRow(
        leading: const AppBrandMark(size: AppSizes.icon32),
        title: name,
        detail: 'Our bot. This is its name on Discord too.',
      ),
      SettingsCardBlock(
        gap: AppSpacing.s12,
        children: [
          _Point('It copies channels, messages and files into $space.'),
          const _Point('It only reads. Nothing changes in your channels.'),
          const _Point('It leaves automatically when it is done.'),
        ],
      ),
    ],
  );
}

class _Point extends StatelessWidget {
  const _Point(this.words);

  final String words;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: AppSpacing.s12,
      children: [
        Icon(AppIcons.check, size: AppSizes.icon16, color: tokens.accent),
        Expanded(
          child: Text(
            words,
            style: AppText.ui.copyWith(color: tokens.textPrimary),
          ),
        ),
      ],
    );
  }
}

/// Servers the bot is in already, which need no other way to Discord.
class _Servers extends StatelessWidget {
  const _Servers(this.servers, {required this.isBusy, required this.onChoose});

  final List<HostServer> servers;
  final bool isBusy;
  final ValueChanged<HostServer> onChoose;

  @override
  Widget build(BuildContext context) => SettingsSectionCard(
    title: 'Our bot is there already',
    topGap: AppSpacing.s20,
    children: [
      for (final server in servers)
        SettingsDetailRow(
          icon: AppIcons.serverSwitcher,
          title: server.name,
          detail: switch (server.takenBy) {
            final space? => 'Copied into $space.',
            null when server.isTheirs => 'You are its owner.',
            null => 'Its owner must approve first.',
          },
          trailing: server.takenBy == null
              ? AppButton(
                  label: 'Choose',
                  semanticLabel: 'Choose ${server.name}',
                  size: AppButtonSize.sm,
                  disabled: isBusy,
                  onPressed: () => onChoose(server),
                )
              : null,
        ),
    ],
  );
}
