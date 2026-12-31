// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the owner settles with whoever hosts this Space: the plan and closing,
/// on a page in the browser, and the way back in after a lost password.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../auth/widgets/reauth_sheet.dart';
import '../../messages/widgets/message_row_identity.dart' show formatMessageDay;
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_empty.dart';
import '../../settings/widgets/settings_info_line.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/host.dart';
import '../providers/host_words.dart';
import '../widgets/host_action.dart';
import '../widgets/host_person_card.dart';
import '../widgets/open_host_page.dart';

const hostingTitle = 'Hosting';

class HostingPane extends ConsumerWidget {
  const HostingPane({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(hostFollowProvider);
    final asked = ref.watch(hostProvider);
    return AppAsyncView<({api.Host? host})>(
      value: AppAsyncState(
        data: asked.hasValue ? (host: asked.value) : null,
        error: asked.error,
      ),
      center: false,
      errorMessage: 'Could not ask how this Space is hosted.',
      onRetry: () => ref.invalidate(hostProvider),
      data: (context, answer) => switch (answer.host) {
        null => const SettingsSectionCard(
          children: [
            SettingsEmptyState(
              icon: AppIcons.storage,
              title: 'Nobody else hosts this Space.',
            ),
          ],
        ),
        final host => _Hosted(host),
      },
    );
  }
}

class _Hosted extends ConsumerWidget {
  const _Hosted(this.host);

  final api.Host host;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notes = [for (final note in host.notes) ?noteWords(note)];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (host.isAway)
          const Padding(
            padding: EdgeInsets.only(top: AppSpacing.s16),
            child: AppCallout(child: Text(hostAwayWords)),
          ),
        if (host.cameAs != null) HostPersonCard(host),
        SettingsSectionCard(
          topGap: AppSpacing.s16,
          children: [
            for (final note in notes) SettingsInfoLine(note, warn: true),
            if (ref.watch(phoneAppProvider))
              const SettingsDetailRow(
                icon: AppIcons.storage,
                title: 'Closing and moving out',
                detail: 'Open this Space in a browser.',
              )
            else
              const _PlanRow(),
            // Unknown while the host is away and nothing was known before.
            if (!host.isAway || host.botName != null) _WayBackRow(host),
          ],
        ),
      ],
    );
  }
}

class _PlanRow extends ConsumerStatefulWidget {
  const _PlanRow();

  @override
  ConsumerState<_PlanRow> createState() => _PlanRowState();
}

class _PlanRowState extends ConsumerState<_PlanRow> with HostActionState {
  static const _open = 'open the page';

  @override
  Widget build(BuildContext context) => _WithFailure(
    failureShown(),
    SettingsDetailRow(
      icon: AppIcons.storage,
      title: 'Plan and closing',
      detail: 'The plan, moving out and closing, in your browser.',
      trailing: AppButton(
        label: 'Open',
        semanticLabel: 'Open plan and closing in the browser',
        trailingIcon: AppIcons.externalLink,
        size: AppButtonSize.sm,
        busy: isRunning(_open),
        onPressed: () =>
            unawaited(ask(_open, () => openHostPage(context, ref))),
      ),
    ),
  );
}

class _WayBackRow extends ConsumerStatefulWidget {
  const _WayBackRow(this.known);

  final api.Host known;

  @override
  ConsumerState<_WayBackRow> createState() => _WayBackRowState();
}

class _WayBackRowState extends ConsumerState<_WayBackRow> with HostActionState {
  static const _remove = 'remove Discord sign-in';

  Future<void> _forget() async {
    final controller = host;
    await showReauthSheet(
      context,
      title: 'Remove Discord sign-in?',
      description: 'You can no longer sign in with Discord.',
      submitLabel: 'Remove',
      dangerous: true,
      onSubmit: (password, _) async {
        try {
          await controller.removeWayBack(password: password);
          return null;
        } on api.ApiException catch (error, stack) {
          return switch (error) {
            api.ConflictException() ||
            api.UnavailableException() => hostFailure(_remove, error, stack),
            _ => reauthFailure(error, _remove),
          };
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final wayBack = widget.known.wayBack;
    final trip = widget.known.trip;
    final said = trip != null && trip.purpose == api.HostTripFor.wayBack
        ? tripWords(trip.end)
        : null;
    return _WithFailure(
      failureShown(),
      SettingsDetailRow(
        icon: AppIcons.changePassword,
        title: 'If you forget your password',
        detail: switch (wayBack) {
          null => said ?? 'No way to recover your account yet.',
          final way => 'Discord sign-in is on since ${_sinceDay(way.since)}.',
        },
        trailing: wayBack == null
            ? AppButton(
                label: 'Connect Discord',
                trailingIcon: AppIcons.externalLink,
                size: AppButtonSize.sm,
                busy: isRunning(HostActionState.toDiscord),
                onPressed: () =>
                    unawaited(goToDiscord(api.HostTripFor.wayBack)),
              )
            : AppButton(
                label: 'Remove',
                semanticLabel: 'Remove Discord sign-in',
                size: AppButtonSize.sm,
                onPressed: () => unawaited(_forget()),
              ),
        stackTrailingWhenNarrow: true,
        stackBelowWidth: 380,
      ),
    );
  }
}

/// A row with the failure of its button inside the same card.
class _WithFailure extends StatelessWidget {
  const _WithFailure(this.failure, this.row);

  final Widget failure;
  final Widget row;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      row,
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s16),
        child: failure,
      ),
    ],
  );
}

/// The day as it reads in the middle of a sentence.
String _sinceDay(int epochMs) => switch (formatMessageDay(epochMs)) {
  final day && ('Today' || 'Yesterday') => day.toLowerCase(),
  final day => day,
};
