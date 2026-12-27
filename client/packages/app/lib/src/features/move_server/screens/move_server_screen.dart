// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Moving a Discord server or a Slack workspace into this Space, from the
/// bot's token or the export file to the report. One pane whose cards follow the state of the copy
/// (docs/discord-compat/import-screens.md); for the Space owner only.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/admin_providers.dart';
import '../../../routing/routes.dart';
import '../../settings/screens/settings_screen_scaffold.dart';
import '../../settings/widgets/settings_empty.dart';
import '../../settings/widgets/settings_info_line.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../../members/providers/member_presence.dart';
import '../providers/import_offer.dart';
import '../providers/move_server.dart';
import '../providers/move_server_news.dart';
import '../providers/move_server_words.dart';
import '../widgets/move_server_from.dart';
import '../widgets/move_server_choose.dart';
import '../widgets/move_server_claiming.dart';
import '../widgets/move_server_consent.dart';
import '../widgets/move_server_gone.dart';
import '../widgets/move_server_outcome.dart';
import '../widgets/move_server_people.dart';
import '../widgets/move_server_progress.dart';
import '../widgets/move_server_ready.dart';
import '../widgets/move_server_removal.dart';
import '../widgets/move_server_token.dart';
import '../widgets/slack_preview.dart';
import '../widgets/slack_upload_card.dart';

const moveServerTitle = 'Import a server';

class MoveServerScreen extends StatelessWidget {
  const MoveServerScreen({super.key});

  @override
  Widget build(BuildContext context) => const SettingsScreenScaffold(
    title: moveServerTitle,
    backTooltip: 'Back to Space settings',
    backFallback: Routes.spaceSettings,
    child: MoveServerPane(),
  );
}

class MoveServerPane extends ConsumerWidget {
  const MoveServerPane({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(roleLadderProvider).isOwner) {
      return const _Nothing(
        icon: AppIcons.shield,
        title: 'Only the owner of this Space can import a server.',
      );
    }
    final container = ProviderScope.containerOf(context, listen: false);
    ref.listen(discordImportProvider, (_, next) {
      final news = newsOf(next.valueOrNull?.import, now: DateTime.now());
      if (news != null) unawaited(sawMoveServerNews(container, news.key));
      if (next.valueOrNull case final seen?) _passOn(container, seen);
    });
    final overview = ref.watch(discordImportProvider);
    return AppAsyncView<_Answer>(
      value: AppAsyncState(
        data: overview.hasValue ? (overview: overview.value) : null,
        error: overview.error,
      ),
      center: false,
      errorMessage: switch (overview.valueOrNull) {
        final known? when changesByItself(known) =>
          'This server does not answer right now. The page goes on by itself '
              'once it is back.',
        _ => 'Could not load the copy.',
      },
      onRetry: () => ref.invalidate(discordImportProvider),
      data: (context, answer) => answer.overview == null
          ? const _Nothing(
              icon: AppIcons.moveIntoCategory,
              title: 'This server cannot copy from elsewhere yet.',
              detail: 'Update it first.',
            )
          : _States(answer.overview!),
    );
  }
}

/// Tells the rest of the app when this page sees an import appear or go.
void _passOn(ProviderContainer container, api.DiscordImportOverview seen) {
  if (!container.exists(latestImportOverviewProvider)) return;
  if (container.read(hasImportProvider) != hasImport(seen)) {
    container.invalidate(latestImportOverviewProvider);
  }
}

typedef _Answer = ({api.DiscordImportOverview? overview});

class _Nothing extends StatelessWidget {
  const _Nothing({required this.icon, required this.title, this.detail});

  final IconData icon;
  final String title;
  final String? detail;

  @override
  Widget build(BuildContext context) => SettingsSectionCard(
    children: [SettingsEmptyState(icon: icon, title: title, detail: detail)],
  );
}

class _States extends StatelessWidget {
  const _States(this.overview);

  final api.DiscordImportOverview overview;

  @override
  Widget build(BuildContext context) {
    final import = overview.import;
    final removal = overview.removal;
    if (removal != null && removalGoesOn(overview)) {
      return MoveServerRemoving(removal);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (removal != null && _isNews(removal, import))
          MoveServerRemoved(removal),
        if (overview.gone.isNotEmpty) MoveServerGone(overview.gone),
        ..._newest(import),
        if (overview.copied case final copied?) ..._here(copied),
      ],
    );
  }

  /// What the state of the newest copy asks for.
  List<Widget> _newest(api.DiscordImport? import) => [
    if (wantsAnotherToken(import) &&
        import?.state != api.DiscordImportState.waiting)
      MoveServerNewToken(import!),
    ...switch (import?.state) {
      api.DiscordImportState.waiting => [
        switch (import!.export) {
          final export? => SlackUploadCard(import, export),
          null => MoveServerConsent(import),
        },
      ],
      api.DiscordImportState.ready => [
        if (import!.export?.preview case final preview?) SlackPreview(preview),
        MoveServerChoose(import, key: ValueKey(import.id)),
      ],
      api.DiscordImportState.running ||
      api.DiscordImportState.paused => [MoveServerProgress(import!)],
      _ => _beginning(),
    },
  ];

  /// The server that is here, which the newest copy need not be about.
  List<Widget> _here(api.DiscordImportCopied copied) => [
    if (copied.hasPeople)
      MoveServerNames(shown: overview.namesShown, origin: copied.origin),
    if (overview.import?.state.isOver ?? true) MoveServerRemoval(copied),
  ];

  /// Until the next copy begins; one of two servers can go while the other's copy is the newest.
  static bool _isNews(
    api.DiscordImportRemoval removal,
    api.DiscordImport? import,
  ) => import == null || (removal.finishedAt ?? 0) >= import.createdAt;

  /// The newest copy, if it was cancelled or failed after the last one that counts.
  api.DiscordImport? _endedSince() {
    final import = overview.import;
    if (import == null || import.id == overview.lastCopy?.id) return null;
    if (import.state == api.DiscordImportState.done) return null;
    final removal = overview.removal;
    return removal != null && _isNews(removal, import) ? null : import;
  }

  /// Nothing is being copied: what the last copy came to, and a new one.
  List<Widget> _beginning() {
    final last = overview.lastCopy;
    final newer = _endedSince();
    final hasPeople = overview.copied?.hasPeople ?? false;
    final origin = overview.copied?.origin ?? last?.origin;
    final claiming = MoveServerClaiming(
      namesShown: overview.namesShown,
      origin: origin ?? api.ImportOrigin.discord,
    );
    final isReady = newer == null && last?.state == api.DiscordImportState.done;
    return [
      if (isReady) MoveServerReady(hasPeople: hasPeople, origin: last!.origin),
      if (isReady && hasPeople) claiming,
      if (last != null)
        MoveServerOutcome(last, newer: newer)
      else if (newer != null)
        _OnlyEnded(newer),
      if (!isReady && hasPeople) claiming,
      MoveServerHeldBack(overview),
      _Start(hasImport: hasImport(overview), child: _from(overview.import)),
    ];
  }

  Widget _from(api.DiscordImport? import) => MoveServerFrom(
    key: ValueKey(import?.id),
    last: import?.origin,
    lastBot: import?.origin == api.ImportOrigin.discord
        ? import?.botName
        : null,
    withContents: overview.lastCopy == null,
  );
}

/// The steps to a new import, or why there are none.
class _Start extends ConsumerWidget {
  const _Start({required this.hasImport, required this.child});

  final bool hasImport;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (hasImport) return child;
    return switch (ref.watch(spaceIsNewProvider)) {
      true => child,
      false => const _Nothing(
        icon: AppIcons.moveIntoCategory,
        title: 'Import a server when a Space is new.',
      ),
      null when ref.watch(membersProvider).hasError => AppErrorState(
        message: 'Could not check whether this Space is new.',
        onRetry: () => ref.invalidate(membersProvider),
      ),
      null => const SizedBox.shrink(),
    };
  }
}

/// A copy that was cancelled or failed, with no finished one before it.
class _OnlyEnded extends StatelessWidget {
  const _OnlyEnded(this.import);

  final api.DiscordImport import;

  @override
  Widget build(BuildContext context) => SettingsSectionCard(
    title: switch (import.guildName) {
      final name? when name.isNotEmpty => name,
      _ => 'The last copy',
    },
    children: [
      MoveServerNewerEnded(import),
      if (import.origin == api.ImportOrigin.discord)
        const SettingsInfoLine(botAfterwards),
    ],
  );
}
