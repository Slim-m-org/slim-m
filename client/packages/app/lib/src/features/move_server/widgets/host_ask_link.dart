// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The link with which the owner of a Discord server agrees to its copy.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show Host, HostAsk;
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/toasts.dart';
import '../../../widgets/copy_with_notice.dart';
import '../../host/widgets/host_action.dart';
import '../../messages/widgets/message_row_identity.dart' show formatMessageDay;
import '../../settings/widgets/settings_section_header.dart';
import '../providers/move_step.dart';
import 'move_step_heading.dart';

/// The page on which the owner of a Discord server agrees, for the copy and for
/// keeping up with it.
class HostAskLink extends ConsumerWidget {
  const HostAskLink(
    this.url, {
    super.key,
    required this.until,
    this.title,
    this.description,
    this.topGap = AppSpacing.s16,
    this.isCopyMain = true,
    this.below = const [],
  });

  /// Null once it ran out or was turned down.
  final String? url;
  final int until;

  final String? title;
  final String? description;
  final double topGap;

  /// Whether copying the link is the page's main action.
  final bool isCopyMain;

  /// What else can be done with it.
  final List<Widget> below;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final url = this.url;
    return SettingsSectionCard(
      title: title,
      description: description,
      topGap: topGap,
      children: [
        SettingsCardBlock(
          gap: AppSpacing.s12,
          children: [
            if (url != null)
              SelectableText(
                url,
                style: AppText.ui.copyWith(
                  color: tokens.textPrimary,
                  fontFamily: AppFonts.mono,
                ),
              ),
            Text(
              url == null
                  ? 'The old link no longer works.'
                  : 'It works until ${formatMessageDay(until)}.',
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
            if (url != null)
              AppButton(
                label: 'Copy link',
                icon: AppIcons.copy,
                variant: isCopyMain
                    ? AppButtonVariant.primary
                    : AppButtonVariant.secondary,
                full: true,
                onPressed: () => unawaited(
                  copyWithNotice(
                    ref.read(toastsProvider.notifier),
                    url,
                    'Link copied.',
                  ),
                ),
              ),
            ...below,
          ],
        ),
      ],
    );
  }
}

/// The link while its owner may still pick any server.
class HostBringLink extends StatelessWidget {
  const HostBringLink(this.link, {super.key});

  final HostAsk link;

  @override
  Widget build(BuildContext context) {
    final isOpen = link.server == null;
    return HostAskLink(
      link.url,
      until: link.until,
      title: isOpen ? 'Approval link for the owner' : null,
      description: isOpen
          ? 'They pick the server and need no slim-m account.'
          : null,
      topGap: isOpen ? AppSpacing.s20 : AppSpacing.s16,
      isCopyMain: !isOpen,
    );
  }
}

/// Waiting for the owner of a server that somebody else brought.
class HostAsked extends ConsumerStatefulWidget {
  const HostAsked(this.known, {super.key});

  final Host known;

  @override
  ConsumerState<HostAsked> createState() => _HostAskedState();
}

class _HostAskedState extends ConsumerState<HostAsked> with HostActionState {
  static const _makeLink = 'make the link';
  static const _leave = 'remove our bot';

  Future<void> _another() {
    ref.read(moveWayPickProvider.notifier).state = MoveWay.host;
    return ask(_leave, host.letGo);
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      switch (widget.known.ask) {
        final link? => HostBringLink(link),
        null => MoveStepButton(
          button: AppButton(
            label: 'Create link',
            variant: AppButtonVariant.primary,
            size: AppButtonSize.lg,
            full: true,
            busy: isRunning(_makeLink),
            onPressed: () => unawaited(ask(_makeLink, host.askOwner)),
          ),
        ),
      },
      failureShown(),
      MoveStepWayOut(
        'Choose another server',
        onPressed: isBusy ? null : () => unawaited(_another()),
      ),
    ],
  );
}
