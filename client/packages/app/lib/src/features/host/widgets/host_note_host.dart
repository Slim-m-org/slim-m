// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Above the signed-in shell: asks the owner whether it was they who want a new
/// password, and opens the page for moving a group here when something asks.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart'
    show Host, HostMoveState, HostTripEnd, HostTripFor;
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/routes.dart';
import '../../../routing/space_panes.dart';
import '../../../widgets/banner_host_layout.dart';
import '../../admin_setup/providers/admin_setup_controller.dart';
import '../../first_run/providers/first_run_controller.dart';
import '../../move_server/providers/move_step.dart';
import '../providers/host.dart';
import 'host_action.dart';

/// The page is wanted, and nothing that comes before it is on the screen.
final _isMoveDueProvider = Provider.autoDispose<bool>(
  (ref) =>
      ref.watch(moveServerWantedProvider) &&
      ref.watch(
        adminSetupControllerProvider.select(
          (setup) => setup.asking != SetupQuestion.name,
        ),
      ) &&
      !ref.watch(firstRunControllerProvider.select((it) => it.active)),
);

/// Whether somebody who just arrived has something to see on the move page.
bool _wantsMovePage(Host host) {
  // The question about a new password goes first, and nothing covers it.
  if (host.reset != null) return false;
  return switch (host.trip) {
    (purpose: HostTripFor.post, end: _) => true,
    // The host remembers a trip for a while, longer than a short copy takes.
    (purpose: HostTripFor.bring, :final end) =>
      end != HostTripEnd.ok ||
          host.move?.state != HostMoveState.done &&
              host.move?.state != HostMoveState.stopped,
    // Its owner may have agreed while the app was closed.
    _ => host.move?.state == HostMoveState.chosen,
  };
}

class HostNoteHost extends ConsumerStatefulWidget {
  const HostNoteHost({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<HostNoteHost> createState() => _HostNoteHostState();
}

class _HostNoteHostState extends ConsumerState<HostNoteHost> {
  /// Only the first answer after a start can be of somebody who comes back from Discord in a new window.
  bool _hasLooked = false;

  void _openMove() {
    if (!mounted) return;
    ref.read(moveServerWantedProvider.notifier).state = false;
    unawaited(
      context.push(
        Routes.spaceSettingsPane(
          SpacePane.importExport,
          page: SpaceSubPage.import,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(_isMoveDueProvider, (_, isDue) {
      if (isDue) _openMove();
    });
    ref.listen(hostProvider, (_, next) {
      final host = next.valueOrNull;
      if (host == null || _hasLooked) return;
      _hasLooked = true;
      if (host.trip?.purpose == HostTripFor.wayBack) {
        unawaited(context.push(Routes.spaceSettingsPane(SpacePane.hosting)));
      } else if (_wantsMovePage(host)) {
        ref.read(moveServerWantedProvider.notifier).state = true;
      }
    });
    final isAsked = ref.watch(
      hostProvider.select((host) => host.valueOrNull?.reset != null),
    );
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return BannerHostLayout(
      banner: isAsked
          ? Material(
              color: tokens.surfaceBase,
              child: const SafeArea(bottom: false, child: _ResetNote()),
            )
          : null,
      child: widget.child,
    );
  }
}

class _ResetNote extends ConsumerStatefulWidget {
  const _ResetNote();

  @override
  ConsumerState<_ResetNote> createState() => _ResetNoteState();
}

class _ResetNoteState extends ConsumerState<_ResetNote> with HostActionState {
  static const _yes = 'send your answer';
  static const _no = 'stop it';

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Semantics(
      liveRegion: true,
      child: AppCallout(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'A password reset was requested for you',
              style: AppText.ui.copyWith(
                color: tokens.textPrimary,
                fontWeight: AppWeights.semi,
              ),
            ),
            Text(
              'Someone proved they own this Space. Was that you?',
              style: AppText.ui.copyWith(color: tokens.textPrimary),
            ),
            const SizedBox(height: AppSpacing.s8),
            Wrap(
              spacing: AppSpacing.s8,
              runSpacing: AppSpacing.s8,
              children: [
                AppButton(
                  label: 'No, cancel it',
                  variant: AppButtonVariant.danger,
                  size: AppButtonSize.sm,
                  busy: isRunning(_no),
                  onPressed: () =>
                      unawaited(ask(_no, () => host.answerReset(isMe: false))),
                ),
                AppButton(
                  label: 'Yes, that was me',
                  size: AppButtonSize.sm,
                  busy: isRunning(_yes),
                  onPressed: () =>
                      unawaited(ask(_yes, () => host.answerReset(isMe: true))),
                ),
              ],
            ),
            failureShown(),
          ],
        ),
      ),
    );
  }
}
