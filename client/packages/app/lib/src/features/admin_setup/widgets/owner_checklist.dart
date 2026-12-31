// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a new owner may want to do next, each a tap away and none of it owed.
///
/// On the home where there is room for it, and behind one row above the
/// channels on a phone, where the channel list is the home.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../api_failure.dart';
import '../../../providers/admin_providers.dart';
import '../../../providers/server_info.dart';
import '../../../routing/routes.dart';
import '../../../routing/space_panes.dart';
import '../../first_run/providers/first_run_controller.dart';
import '../../members/widgets/invite_friend.dart';
import '../../move_server/providers/host_move.dart';
import '../../move_server/providers/import_offer.dart';
import '../../move_server/providers/move_server_news.dart';
import '../../move_server/providers/move_step.dart';
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/admin_setup_controller.dart';

const _title = 'Next steps';

/// Whether the list belongs on screen for whoever is signed in.
bool watchOwnerChecklist(WidgetRef ref) =>
    ref.watch(adminSetupControllerProvider.select((s) => s.owed)) &&
    !ref.watch(readOnlySpaceProvider);

/// The move on the host's page, which concerns the owner alone.
api.DiscordHostMove? _watchHost(WidgetRef ref) =>
    ref.watch(roleLadderProvider).isOwner ? ref.watch(hostMoveProvider) : null;

class OwnerChecklist extends ConsumerStatefulWidget {
  const OwnerChecklist({super.key, this.leave});

  /// Closes the sheet the list is in before a step opens; null on the home.
  final VoidCallback? leave;

  @override
  ConsumerState<OwnerChecklist> createState() => _OwnerChecklistState();
}

class _OwnerChecklistState extends ConsumerState<OwnerChecklist> {
  String? _failure;

  Future<void> _putAway() async {
    try {
      await ref.read(adminSetupControllerProvider.notifier).putAway();
      widget.leave?.call();
    } on api.ApiException catch (e, stack) {
      final sentence = reportFailureSentence(
        api.LogTag.ui,
        'hide the list',
        e,
        stack,
      );
      if (mounted) setState(() => _failure = sentence);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Read off the shell, since a step outlives the sheet it was picked in.
    final shell = Navigator.of(context, rootNavigator: true).context;
    final hasIcon = ref.watch(
      serverInfoProvider.select((s) => s.valueOrNull?.iconUpdatedAt != null),
    );
    final joined = ref.watch(
      invitesProvider.select(
        (s) => s.valueOrNull?.items.any((i) => i.uses > 0) ?? false,
      ),
    );
    final hasProfile = !ref.watch(
      firstRunControllerProvider.select((s) => s.offered),
    );
    final host = _watchHost(ref);
    final nextStep = host?.nextStep;
    final router = GoRouter.of(context);
    final container = ProviderScope.containerOf(context, listen: false);
    return SettingsSectionCard(
      title: _title,
      topGap: widget.leave == null ? kSettingsSectionTopGap : 0,
      trailing: AppButton(
        label: 'Hide',
        variant: AppButtonVariant.ghost,
        size: AppButtonSize.sm,
        onPressed: () => unawaited(_putAway()),
      ),
      children: [
        if (_failure case final failure?)
          AppErrorState(
            message: failure,
            onRetry: () => unawaited(_putAway()),
            onDismiss: () => setState(() => _failure = null),
          ),
        if (host != null && nextStep != null)
          _step(
            AppIcons.moveIntoCategory,
            nextStep,
            () => unawaited(
              host.page == null
                  ? router.push(
                      Routes.spaceSettingsPane(
                        SpacePane.importExport,
                        page: SpaceSubPage.import,
                      ),
                    )
                  : container.read(hostPageOpenerProvider)(
                      Uri.parse(host.page!),
                    ),
            ),
          ),
        _step(
          AppIcons.invite,
          'Invite friends',
          done: joined,
          () => unawaited(inviteAFriend(shell)),
        ),
        _step(
          AppIcons.appearance,
          'Add a Space picture',
          done: hasIcon,
          () =>
              unawaited(router.push(Routes.spaceSettingsPane(SpacePane.look))),
        ),
        _step(
          AppIcons.account,
          'Set up your profile',
          done: hasProfile,
          container.read(firstRunControllerProvider.notifier).start,
        ),
        if (nextStep == null &&
            !ref.watch(copyRunsProvider) &&
            ref.watch(roleLadderProvider).isOwner &&
            (ref.watch(hasImportProvider) ||
                ref.watch(spaceIsNewProvider) == true ||
                ref.watch(hostBringsProvider)))
          _step(
            AppIcons.moveIntoCategory,
            'Import a server',
            () => unawaited(
              router.push(
                Routes.spaceSettingsPane(
                  SpacePane.importExport,
                  page: SpaceSubPage.import,
                ),
              ),
            ),
          ),
        _step(
          AppIcons.settings,
          'All Space choices',
          container.read(adminSetupControllerProvider.notifier).open,
        ),
      ],
    );
  }

  Widget _step(
    IconData icon,
    String title,
    VoidCallback open, {
    bool done = false,
  }) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return SettingsDetailRow(
      icon: icon,
      title: title,
      onTapSemanticLabel: done ? '$title, done' : null,
      trailing: Icon(
        done ? AppIcons.check : AppIcons.chevronRight,
        size: AppSizes.icon16,
        color: done ? tokens.accent : tokens.textSecondary,
      ),
      onTap: () {
        widget.leave?.call();
        open();
      },
    );
  }
}

/// The list's row above a phone's channels.
class OwnerChecklistRow extends ConsumerWidget {
  const OwnerChecklistRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (MediaQuery.sizeOf(context).width >= kCompactWidth ||
        !watchOwnerChecklist(ref)) {
      return const SizedBox.shrink();
    }
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s12),
      child: Material(
        color: tokens.accentSoft,
        borderRadius: BorderRadius.circular(AppRadii.card),
        clipBehavior: Clip.antiAlias,
        child: AppCardRowScope(
          child: SettingsDetailRow(
            leading: Icon(
              AppIcons.boxMark.on,
              size: AppSizes.icon20,
              color: tokens.accent,
            ),
            title: _title,
            detail: switch (_watchHost(ref)?.nextStep) {
              final step? => '$step, and more.',
              null => 'Invite friends, add a picture, and more.',
            },
            trailing: const Icon(AppIcons.chevronRight, size: AppSizes.icon16),
            onTap: () => unawaited(
              showAppSheet<void>(
                context,
                semanticLabel: _title,
                builder: (sheet) => Padding(
                  padding: const EdgeInsets.all(AppSpacing.s16),
                  child: OwnerChecklist(leave: () => Navigator.of(sheet).pop()),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
