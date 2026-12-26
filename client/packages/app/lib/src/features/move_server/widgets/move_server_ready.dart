// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The first card after a copy: what the owner needs to open the doors.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' show ImportOrigin;
import 'package:slimm_design_system/design_system.dart';

import '../../../invite_link.dart';
import '../../../providers/providers.dart';
import '../../../providers/server_info.dart';
import '../../../providers/toasts.dart';
import '../../../routing/routes.dart';
import '../../../widgets/run_guarded.dart';
import '../../members/providers/member_actions.dart';
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_info_line.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/move_server.dart';
import '../providers/move_server_words.dart';

/// Long enough for people who rarely look there.
const _inviteLifetime = Duration(days: 30);

class MoveServerReady extends ConsumerStatefulWidget {
  const MoveServerReady({
    super.key,
    required this.hasPeople,
    required this.origin,
  });

  final ImportOrigin origin;

  /// Somebody who was copied has not claimed their messages yet.
  final bool hasPeople;

  @override
  ConsumerState<MoveServerReady> createState() => _MoveServerReadyState();
}

class _MoveServerReadyState extends ConsumerState<MoveServerReady>
    with GuardedActionState<MoveServerReady> {
  bool _busy = false;

  /// What to paste there, once its invite is made.
  String? _text;

  Future<void> _make({required String space, required String? claiming}) async {
    final server = ref.read(serverUrlProvider);
    final actions = ref.read(memberActionsProvider);
    setState(() => _busy = true);
    String? text;
    await guard(
      whatFailed: 'create the invite',
      action: () async {
        final expires = DateTime.now().add(_inviteLifetime);
        final invite = await actions.createInvite(
          reuse: true,
          expiresAt: expires.millisecondsSinceEpoch,
        );
        text = inviteForOldPlace(
          widget.origin,
          space: space,
          link: buildInviteLink(server: server, code: invite.code),
          claiming: claiming,
        );
      },
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _text = text ?? _text;
    });
  }

  void _copy(String text) {
    unawaited(Clipboard.setData(ClipboardData(text: text)));
    ref
        .read(toastsProvider.notifier)
        .show('Invite copied.', severity: AppToastSeverity.success);
  }

  @override
  Widget build(BuildContext context) {
    final server = ref.watch(serverInfoProvider).valueOrNull;
    final links = ref.watch(linkingOfferedProvider(widget.origin));
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final text = _text;
    return SettingsSectionCard(
      title: widget.origin == ImportOrigin.slack
          ? 'Your workspace is here'
          : 'Your server is here',
      description: 'Now bring your people.',
      children: [
        SettingsDetailRow(
          icon: AppIcons.hash,
          title: 'Look around first',
          detail: 'Say hello, and see that the channels are right.',
          trailing: AppButton(
            label: 'Open the Space',
            size: AppButtonSize.sm,
            onPressed: () => context.go(Routes.channels),
          ),
          stackTrailingWhenNarrow: true,
          stackBelowWidth: 340,
        ),
        SettingsDetailRow(
          icon: AppIcons.invite,
          title: 'Invite them on ${widget.origin.label}',
          detail: 'A ready message with a link to the apps and the browser.',
          trailing: text == null
              ? AppButton(
                  label: 'Write the invite',
                  variant: AppButtonVariant.primary,
                  size: AppButtonSize.sm,
                  busy: _busy,
                  onPressed: () => unawaited(
                    _make(
                      space: server?.displayName ?? 'slim-m',
                      claiming: widget.hasPeople
                          ? claimingWords(widget.origin, canLink: links)
                          : null,
                    ),
                  ),
                )
              : null,
          stackTrailingWhenNarrow: true,
          stackBelowWidth: 340,
        ),
        if (actionError case final error?)
          SettingsCardBlock(
            children: [
              AppErrorState(message: error, onDismiss: clearActionError),
            ],
          ),
        if (text != null)
          SettingsCardBlock(
            gap: AppSpacing.s12,
            children: [
              SelectableText(
                text,
                style: AppText.ui.copyWith(color: tokens.textPrimary),
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: AppButton(
                  label: 'Copy',
                  semanticLabel: 'Copy the invite for ${widget.origin.label}',
                  icon: AppIcons.copy,
                  variant: AppButtonVariant.primary,
                  onPressed: () => _copy(text),
                ),
              ),
              Text(
                'Anybody with the link can join, for 30 days.',
                style: AppText.caption.copyWith(color: tokens.textSecondary),
              ),
            ],
          ),
        SettingsInfoLine(
          widget.origin == ImportOrigin.slack
              ? exportAfterwards
              : botAfterwards,
        ),
      ],
    );
  }
}
