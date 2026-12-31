// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The last step: a message to the group where it still is, to copy or to post
/// there through the host.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' show Host, HostTripFor;
import 'package:slimm_design_system/design_system.dart';

import '../../../external_link.dart';
import '../../../invite_link.dart';
import '../../../providers/providers.dart';
import '../../../providers/server_info.dart';
import '../../../providers/toasts.dart';
import '../../../routing/routes.dart';
import '../../../widgets/copy_with_notice.dart';
import '../../../widgets/run_guarded.dart';
import '../../host/providers/host.dart';
import '../../host/providers/host_words.dart';
import '../../host/widgets/host_action.dart';
import '../../members/providers/member_actions.dart';
import '../../settings/providers/linked_accounts.dart'
    show externalUrlLauncherProvider;
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/claim_requests.dart';
import '../providers/move_server_words.dart';
import '../providers/move_step.dart';
import 'move_step_heading.dart';

/// Long enough for people who rarely look there.
const _inviteLifetime = Duration(days: 30);

/// The most Discord takes in one message.
const _longest = 2000;

class MoveTell extends ConsumerStatefulWidget {
  const MoveTell(this.way, {super.key, required this.hasPeople});

  final MoveWay way;

  /// Somebody who was copied has not claimed their messages yet.
  final bool hasPeople;

  @override
  ConsumerState<MoveTell> createState() => _MoveTellState();
}

class _MoveTellState extends ConsumerState<MoveTell> with HostActionState {
  final _text = TextEditingController();
  bool _isReady = false;
  String? _failure;

  @override
  void initState() {
    super.initState();
    unawaited(_write());
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _write() async {
    final origin = widget.way.origin;
    final server = ref.read(serverUrlProvider);
    final actions = ref.read(memberActionsProvider);
    final space = ref.read(serverInfoProvider).valueOrNull?.displayName;
    final claiming = widget.hasPeople
        ? claimingWords(origin, way: ref.read(claimWayProvider(origin)))
        : null;
    String? text;
    final failure = await runGuarded(
      whatFailed: 'create the invite',
      action: () async {
        final expires = DateTime.now().add(_inviteLifetime);
        final invite = await actions.createInvite(
          reuse: true,
          expiresAt: expires.millisecondsSinceEpoch,
        );
        text = inviteForOldPlace(
          origin,
          space: space ?? 'slim-m',
          link: buildInviteLink(server: server, code: invite.code),
          claiming: claiming,
        );
      },
    );
    if (!mounted) return;
    setState(() {
      _failure = failure;
      _isReady = text != null;
      _text.text = text ?? '';
    });
  }

  @override
  Widget build(BuildContext context) {
    final known = ref.watch(hostProvider).valueOrNull;
    final canPost = widget.way == MoveWay.host && known != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: AppSpacing.s16),
        if (_failure case final failure?)
          AppErrorState(message: failure, onRetry: () => unawaited(_write()))
        else ...[
          AppInput(
            key: const Key('move-tell-text'),
            controller: _text,
            enabled: _isReady,
            minLines: 6,
            maxLines: 14,
            maxLength: _longest,
            keyboardType: TextInputType.multiline,
            semanticLabel: 'Message to your group',
            helperText: 'Anybody with this link can join, for 30 days.',
          ),
          if (canPost) _post(known),
          MoveStepButton(
            button: AppButton(
              label: 'Copy text',
              icon: AppIcons.copy,
              variant: canPost
                  ? AppButtonVariant.secondary
                  : AppButtonVariant.primary,
              size: AppButtonSize.lg,
              full: true,
              disabled: !_isReady,
              onPressed: () => unawaited(
                copyWithNotice(
                  ref.read(toastsProvider.notifier),
                  _text.text,
                  'Text copied.',
                ),
              ),
            ),
          ),
        ],
        MoveStepWayOut(
          known?.post?.state == 'posted' ? 'Open the Space' : 'Do this later',
          onPressed: () => context.go(Routes.channels),
        ),
      ],
    );
  }

  Widget _post(Host known) {
    final state = known.post?.state;
    final url = known.post?.url;
    if (state == 'posted') {
      return SettingsSectionCard(
        topGap: AppSpacing.s16,
        children: [
          SettingsDetailRow(
            icon: AppIcons.allPassed,
            title: 'It is on Discord',
            detail: 'We posted it once and kept no access.',
            trailing: url == null
                ? null
                : AppButton(
                    label: 'Look at it',
                    trailingIcon: AppIcons.externalLink,
                    size: AppButtonSize.sm,
                    onPressed: () => unawaited(
                      openExternalHttpUrl(
                        url,
                        launcher: ref.read(externalUrlLauncherProvider),
                      ),
                    ),
                  ),
          ),
        ],
      );
    }
    final trip = known.trip;
    final said = switch (state) {
      final state? => postWords(state, known.move?.server ?? 'that server'),
      null when trip?.purpose == HostTripFor.post => tripWords(trip!.end),
      null => null,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MoveStepButton(
          caption:
              'You choose the channel there. We post this once and keep no '
              'access.',
          button: AppButton(
            label: 'Post on Discord',
            trailingIcon: AppIcons.externalLink,
            variant: AppButtonVariant.primary,
            size: AppButtonSize.lg,
            full: true,
            disabled: !_isReady || state == 'posting',
            busy: isRunning(HostActionState.toDiscord),
            onPressed: () =>
                unawaited(goToDiscord(HostTripFor.post, text: _text.text)),
          ),
        ),
        if (said != null)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.s12),
            child: AppCallout(child: Text(said)),
          ),
        failureShown(),
      ],
    );
  }
}
