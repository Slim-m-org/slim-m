// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Moving a Discord server or a Slack workspace into this Space, from the
/// bot's token or the export file to the report. One pane whose cards follow the state of the copy
/// (docs/discord-compat/import-screens.md): once it is over, what it came to stands
/// first and the way to another copy is folded. For the Space owner only.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/admin_providers.dart';
import '../../discord_sync/providers/discord_sync.dart';
import '../../host/providers/host.dart';
import '../../host/providers/host_words.dart';
import '../../host/widgets/host_person_card.dart';
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_empty.dart';
import '../../settings/widgets/settings_info_line.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../../members/providers/member_presence.dart';
import '../providers/host_move.dart';
import '../providers/import_offer.dart';
import '../providers/move_server.dart';
import '../providers/move_server_news.dart';
import '../providers/move_server_steps.dart' show canCloseWords;
import '../providers/move_server_words.dart';
import '../providers/move_step.dart';
import '../widgets/host_ask_link.dart';
import '../widgets/host_begin.dart';
import '../widgets/host_bring.dart';
import '../widgets/host_trouble_card.dart';
import '../widgets/move_server_again.dart';
import '../widgets/move_server_section.dart' show copyAgain;
import '../widgets/move_server_from.dart';
import '../widgets/move_server_choose.dart';
import '../widgets/move_server_claiming.dart';
import '../widgets/move_server_consent.dart';
import '../widgets/move_server_gone.dart';
import '../widgets/move_server_host.dart';
import '../widgets/move_server_outcome.dart';
import '../widgets/move_server_people.dart';
import '../widgets/move_server_progress.dart';
import '../widgets/move_server_ready.dart';
import '../widgets/move_server_removal.dart';
import '../widgets/move_server_token.dart';
import '../widgets/move_step_heading.dart';
import '../widgets/move_tell.dart';
import '../widgets/move_ways.dart';
import '../widgets/slack_preview.dart';
import '../widgets/slack_upload_card.dart';

const moveServerTitle = 'Import a server';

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
      final news = newsOf(
        next.valueOrNull?.import,
        now: DateTime.now(),
        host: next.valueOrNull?.hostMove,
      );
      if (news != null) unawaited(sawMoveServerNews(container, news.key));
      if (next.valueOrNull case final seen?) _passOn(container, seen);
    });
    // A tab that stayed behind may see only the end of what another one did.
    ref.listen(discordImportProvider, (before, next) {
      final was = before?.valueOrNull;
      final now = next.valueOrNull;
      if (was != null && now != null && was.lastCopy?.id != now.lastCopy?.id) {
        container.read(moveWayPickProvider.notifier).state = null;
      }
    });
    ref.listen(hostProvider, (before, next) {
      final trip = next.valueOrNull?.trip;
      if (before?.valueOrNull != null &&
          trip != before?.valueOrNull?.trip &&
          trip?.purpose == api.HostTripFor.bring &&
          trip?.end == api.HostTripEnd.ok) {
        container.read(moveWayPickProvider.notifier).state = null;
      }
    });
    ref.watch(hostFollowProvider);
    // A copy that began has its way; the next one asks again.
    ref.listen(moveStepProvider, (before, now) {
      if (now?.step == before?.step) return;
      if (now?.step == MoveStage.copying || now?.step == MoveStage.start) {
        container.read(moveWayPickProvider.notifier).state = null;
      }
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
          'This server is not responding. The page reconnects automatically '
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

/// Tells the rest of the app what this page sees, which asks more often.
void _passOn(ProviderContainer container, api.DiscordImportOverview seen) {
  if (!container.exists(latestImportOverviewProvider)) return;
  container.read(latestImportOverviewProvider.notifier).see(seen);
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

/// One page for whoever copies: a heading of the step, then its cards.
class _States extends ConsumerWidget {
  const _States(this.overview);

  final api.DiscordImportOverview overview;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final import = overview.import;
    final removal = overview.removal;
    if (removal != null && removalGoesOn(overview)) {
      return MoveServerRemoving(removal);
    }
    final now = ref.watch(moveStepProvider);
    if (now == null) return const SizedBox.shrink();
    final host = ref.watch(hostProvider).valueOrNull;
    final trouble = host?.move?.trouble;
    final isTelling = now.step == MoveStage.tell;
    if (_hostPage(host) case final move?) return _withHostPage(move);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (removal != null && _isNews(removal, import))
          MoveServerRemoved(removal),
        if (now.step != MoveStage.here) ?_gone,
        MoveStepHeading(now),
        if (host != null && host.isAway)
          const Padding(
            padding: EdgeInsets.only(top: AppSpacing.s16),
            child: AppCallout(child: Text(hostAwayWords)),
          ),
        if (trouble != null && now.step == MoveStage.copying)
          HostTroubleCard(host!.move!),
        if (host?.cameAs != null && !isTelling) HostPersonCard(host!),
        if (_onlyEnded(now) case final ended?)
          _OnlyEnded(ended, host: overview.hostMove),
        ..._step(now, host),
        if (!isTelling) ...[
          if (now.step != MoveStage.here) ?_names,
          if (overview.copied case final copied?
              when import?.state.isOver ?? true)
            MoveServerRemoval(copied),
        ],
      ],
    );
  }

  /// The host's page, where this Space does not speak to its host itself and
  /// that page has the next step.
  api.DiscordHostMove? _hostPage(api.Host? host) {
    if (host != null || overview.import?.state.isOver == false) return null;
    final move = overview.hostMove;
    return move != null && move.page != null && move.isToBring ? move : null;
  }

  Widget _withHostPage(api.DiscordHostMove move) {
    final last = overview.lastCopy;
    final ended = _endedSince();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ?_gone,
        if (last != null)
          MoveServerOutcome(last, newer: ended, host: overview.hostMove)
        else if (ended != null)
          _OnlyEnded(ended, host: overview.hostMove),
        MoveServerHeldBack(overview),
        MoveServerWithHost(move),
        const _UnlessSyncGoesOn(OwnBotAgain(title: 'Another way')),
        ?_names,
        if (overview.copied case final copied?) MoveServerRemoval(copied),
      ],
    );
  }

  List<Widget> _step(MoveStepNow now, api.Host? host) {
    final import = overview.import;
    final live = import != null && !import.state.isOver ? import : null;
    return [
      if (live != null &&
          wantsAnotherToken(live) &&
          !live.botOfHost &&
          live.state != api.DiscordImportState.waiting)
        MoveServerNewToken(live),
      ...switch (now.step) {
        MoveStage.from => const [_Ways()],
        MoveStage.permission when live != null => [
          switch (live.export) {
            final export? => SlackUploadCard(live, export),
            null => MoveServerConsent(live),
          },
        ],
        MoveStage.permission when now.way == MoveWay.host => [
          if (host!.move?.state == api.HostMoveState.asked)
            HostAsked(host)
          else
            HostBring(host),
        ],
        MoveStage.permission => [_First(now.way!)],
        MoveStage.start when live != null => [
          if (live.export?.preview case final preview?) SlackPreview(preview),
          MoveServerChoose(live, key: ValueKey(live.id)),
        ],
        MoveStage.start => [HostBegin(host!.move!)],
        MoveStage.copying => [
          if (live != null) ...[
            MoveServerProgress(
              live,
              isStuck: host?.move?.trouble != null,
              host: overview.hostMove,
            ),
            // A paused bot is offline on Discord.
            if (live.botOfHost && live.state != api.DiscordImportState.paused)
              _BotOnline(live.botName),
          ] else if (host?.move?.trouble == null)
            const SettingsSectionCard(
              topGap: AppSpacing.s16,
              children: [
                SettingsInfoLine('The copy begins in a moment. $canCloseWords'),
              ],
            ),
        ],
        MoveStage.here => _isHere(now.way!, isHostAsked: host?.move != null),
        MoveStage.tell => [
          MoveTell(now.way!, hasPeople: overview.copied?.hasPeople ?? false),
        ],
      },
    ];
  }

  Widget? get _gone =>
      overview.gone.isEmpty ? null : MoveServerGone(overview.gone);

  /// About the server that is here, which the newest copy need not be about.
  Widget? get _names => switch (overview.copied) {
    final copied? when copied.hasPeople => MoveServerNames(
      shown: overview.namesShown,
      origin: copied.origin,
    ),
    _ => null,
  };

  /// Until the next copy begins; one of two servers can go while the other's copy is the newest.
  static bool _isNews(
    api.DiscordImportRemoval removal,
    api.DiscordImport? import,
  ) => import == null || (removal.finishedAt ?? 0) >= import.createdAt;

  /// The newest copy, if it was cancelled or failed after the last one that counts.
  api.DiscordImport? _endedSince() {
    final import = overview.import;
    if (import == null || !import.state.isOver) return null;
    if (import.id == overview.lastCopy?.id) return null;
    if (import.state == api.DiscordImportState.done) return null;
    final removal = overview.removal;
    return removal != null && _isNews(removal, import) ? null : import;
  }

  /// A copy that ended before any that counts, above the way to another one.
  api.DiscordImport? _onlyEnded(MoveStepNow now) =>
      overview.lastCopy == null &&
          (now.step == MoveStage.from || now.step == MoveStage.permission)
      ? _endedSince()
      : null;

  /// Nothing is being copied: what the last copy came to, and a new one.
  List<Widget> _isHere(MoveWay way, {required bool isHostAsked}) {
    final last = overview.lastCopy!;
    final newer = _endedSince();
    final hasPeople = overview.copied?.hasPeople ?? false;
    final claiming = MoveServerClaiming(
      namesShown: overview.namesShown,
      origin: overview.copied?.origin ?? last.origin,
    );
    final isReady = newer == null && last.state == api.DiscordImportState.done;
    return [
      if (isReady) MoveServerReady(way),
      if (isReady && hasPeople) claiming,
      MoveServerOutcome(
        last,
        newer: newer,
        host: overview.hostMove,
        isBotLeftSaid: isReady && way == MoveWay.host && isHostAsked,
      ),
      if (!isReady && hasPeople) claiming,
      MoveServerHeldBack(overview),
      ?_gone,
      ?_names,
      _UnlessSyncGoesOn(
        MoveServerAgain(
          way,
          key: ValueKey(overview.import?.id),
          lastBot: last.botName,
          isFolded: isReady,
        ),
      ),
    ];
  }
}

/// Another copy would take the bot and its token from a sync that goes on.
class _UnlessSyncGoesOn extends ConsumerWidget {
  const _UnlessSyncGoesOn(this.child);

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      ref.watch(discordSyncGoesOnProvider)
      ? const SettingsSectionCard(
          title: copyAgain,
          children: [SettingsInfoLine('Stop the Discord sync first.')],
        )
      : child;
}

/// Where the copying bot can be seen at work.
class _BotOnline extends StatelessWidget {
  const _BotOnline(this.name);

  final String name;

  @override
  Widget build(BuildContext context) => SettingsSectionCard(
    topGap: AppSpacing.s16,
    children: [
      SettingsDetailRow(
        leading: const AppBrandMark(size: AppSizes.icon32),
        title: '$name is on Discord meanwhile',
        detail: 'It only reads, then it leaves.',
      ),
    ],
  );
}

/// Where the group is now, or why nothing can be brought.
class _Ways extends ConsumerWidget {
  const _Ways();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ways = ref.watch(moveWaysProvider);
    if (ways.isNotEmpty) {
      return MoveWays(
        ways: ways,
        onPick: (way) => ref.read(moveWayPickProvider.notifier).state = way,
      );
    }
    return switch (ref.watch(spaceIsNewProvider)) {
      null when ref.watch(membersProvider).hasError => AppErrorState(
        message: 'Could not check whether this Space is new.',
        onRetry: () => ref.invalidate(membersProvider),
      ),
      null => const SizedBox.shrink(),
      _ => const _Nothing(
        icon: AppIcons.moveIntoCategory,
        title: 'Import a server when a Space is new.',
      ),
    };
  }
}

/// A first copy by a bot of one's own or from an export, or another place.
class _First extends ConsumerWidget {
  const _First(this.way);

  final MoveWay way;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      MoveServerFrom(way, isOnlyWay: ref.watch(moveWaysProvider).length < 2);
}

/// A copy that was cancelled or failed, with no finished one before it.
class _OnlyEnded extends StatelessWidget {
  const _OnlyEnded(this.import, {this.host});

  final api.DiscordImport import;
  final api.DiscordHostMove? host;

  @override
  Widget build(BuildContext context) => SettingsSectionCard(
    title: switch (import.guildName) {
      final name? when name.isNotEmpty => name,
      _ => 'The last copy',
    },
    children: [
      MoveServerNewerEnded(import, host: host),
      if (usedOwnBot(import)) const SettingsInfoLine(botAfterwards),
    ],
  );
}
