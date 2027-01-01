// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where moving a group into this Space stands, the same steps whoever copies:
/// the host's bot, a bot of the owner's own, or the export of a Slack
/// workspace.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../format.dart';
import '../../../providers/session_scope.dart';
import '../../host/providers/host.dart';
import 'import_offer.dart';
import 'move_server.dart';
import 'move_server_news.dart' show hasImport;
import 'slack_upload.dart';

enum MoveStage { from, permission, start, copying, here, tell }

enum MoveWay {
  /// The bot of whoever hosts this Space.
  host,
  ownBot,
  slack;

  ImportOrigin get origin =>
      this == slack ? ImportOrigin.slack : ImportOrigin.discord;
}

/// The heading of a step, and who copies; [way] is null while that is asked.
class MoveStepNow {
  const MoveStepNow(this.step, this.way, {required this.title, this.detail});

  final MoveStage step;
  final MoveWay? way;
  final String title;
  final String? detail;
}

/// The way the owner picked, until a copy begins.
final moveWayPickProvider = StateProvider<MoveWay?>((ref) {
  followSession(ref);
  return null;
});

/// Asks the shell to open the page for moving a group here.
final moveServerWantedProvider = StateProvider<bool>((ref) {
  followSession(ref);
  return false;
});

/// Whether the owner is at the last step, writing to their group. A tab that
/// Discord sent back from posting begins there.
final moveTellingProvider = StateProvider.autoDispose<bool>(
  (ref) => ref.watch(
    hostProvider.select(
      (host) => host.valueOrNull?.trip?.purpose == HostTripFor.post,
    ),
  ),
);

/// The ways to a new copy, in the order they are offered.
final moveWaysProvider = Provider.autoDispose<List<MoveWay>>((ref) {
  final host = ref.watch(hostProvider).valueOrNull;
  // Once a copy is here another one goes on from it, however many joined since.
  final overview = ref.watch(discordImportProvider).valueOrNull;
  final canOwn =
      (ref.watch(spaceIsNewProvider) ?? false) ||
      (overview != null && hasImport(overview));
  return [
    if (host?.isBotOffered ?? false) MoveWay.host,
    if (canOwn) MoveWay.ownBot,
    if (canOwn && ref.watch(slackOfferedProvider)) MoveWay.slack,
  ];
});

/// Whether the host has a bot that brings a group here.
final hostBringsProvider = Provider.autoDispose<bool>(
  (ref) => ref.watch(
    hostProvider.select((host) => host.valueOrNull?.isBotOffered ?? false),
  ),
);

/// The copy that was last seen under way. Once that one is over, the host has
/// not noticed yet, and what it says about a copy is old.
class SeenCopy {
  String? _id;

  bool hasEnded(DiscordImport? import, Host? host) {
    // From here the host begins another one.
    if (host?.move?.state == HostMoveState.chosen) _id = null;
    if (import == null) return false;
    if (!import.state.isOver) _id = import.id;
    return import.state.isOver && import.id == _id;
  }
}

final seenCopyProvider = Provider<SeenCopy>((ref) => SeenCopy());

/// Null until the server has said how the copy stands.
final moveStepProvider = Provider.autoDispose<MoveStepNow?>((ref) {
  final overview = ref.watch(discordImportProvider).valueOrNull;
  final host = ref.watch(hostProvider).valueOrNull;
  if (overview == null) return null;
  return moveStepOf(
    overview,
    host,
    hasEnded: ref.watch(seenCopyProvider).hasEnded(overview.import, host),
    pick: ref.watch(moveWayPickProvider),
    ways: ref.watch(moveWaysProvider),
    isTelling: ref.watch(moveTellingProvider),
  );
});

/// Until the host's copy has begun, the host decides; from then on the copy.
MoveStepNow moveStepOf(
  DiscordImportOverview overview,
  Host? host, {
  required MoveWay? pick,
  required List<MoveWay> ways,
  required bool isTelling,
  bool hasEnded = false,
}) {
  final import = overview.import;
  final move = host?.move;
  if (import != null && !import.state.isOver) {
    return _underWay(import, _wayOf(import));
  }
  switch (move?.state) {
    case HostMoveState.asked:
      return MoveStepNow(
        MoveStage.permission,
        MoveWay.host,
        title: '${move!.server} belongs to somebody else',
        detail: 'Send its owner this link. They need no slim-m account.',
      );
    case HostMoveState.chosen:
      return MoveStepNow(
        MoveStage.start,
        MoveWay.host,
        title: 'Copy ${move!.server}?',
        detail: move.counts == null
            ? 'Our bot is in your server, counting messages.'
            : 'Our bot is in your server and has finished counting.',
      );
    case HostMoveState.copying || HostMoveState.paused
        when !hasEnded || move?.trouble != null:
      return MoveStepNow(
        MoveStage.copying,
        MoveWay.host,
        title: 'Copying ${move!.server}',
      );
    default:
  }
  if (pick != null && (pick != MoveWay.host || host != null)) {
    return _permission(pick, host);
  }
  // The tab that picked a way stayed behind, so this one has only the trip.
  if (!isTelling && _isBackEmptyHanded(host?.trip)) {
    return _permission(MoveWay.host, host);
  }
  if (overview.lastCopy case final last?) {
    final way = _wayOf(last);
    if (isTelling) {
      return MoveStepNow(
        MoveStage.tell,
        way,
        title: 'Tell your group',
        detail: 'Edit the text as needed.',
      );
    }
    return _here(last, way);
  }
  if (move != null || host?.ask != null) {
    return _permission(MoveWay.host, host);
  }
  if (ways case [final only] when only != MoveWay.host) {
    return _permission(only, host);
  }
  return const MoveStepNow(
    MoveStage.from,
    null,
    title: whereIsYourGroup,
    detail: weBringItHere,
  );
}

/// A way to Discord that chose nothing, which the step for it says why.
bool _isBackEmptyHanded(HostTrip? trip) =>
    trip != null &&
    trip.purpose == HostTripFor.bring &&
    trip.end != HostTripEnd.ok &&
    trip.end != HostTripEnd.needsOwner;

const whereIsYourGroup = 'Where is your group now?';
const weBringItHere = 'We can bring its channels and old messages here.';

MoveWay _wayOf(DiscordImport import) => switch (import.origin) {
  ImportOrigin.slack => MoveWay.slack,
  _ => import.botOfHost ? MoveWay.host : MoveWay.ownBot,
};

MoveStepNow _permission(MoveWay way, Host? host) {
  final move = host?.move;
  return switch (way) {
    MoveWay.host when move?.state == HostMoveState.refused => MoveStepNow(
      MoveStage.permission,
      way,
      title: 'The owner of ${move!.server} declined',
      detail: move.leftAt == null
          ? 'Nothing was copied.'
          : 'Nothing was copied, and our bot has left.',
    ),
    MoveWay.host => MoveStepNow(
      MoveStage.permission,
      way,
      title: 'Bring your Discord server',
    ),
    MoveWay.ownBot => MoveStepNow(
      MoveStage.permission,
      way,
      title: 'Bring your Discord server',
      detail: 'With a bot of your own.',
    ),
    MoveWay.slack => MoveStepNow(
      MoveStage.permission,
      way,
      title: 'Bring your Slack workspace',
      detail: 'From the export file that Slack gives you.',
    ),
  };
}

MoveStepNow _underWay(DiscordImport import, MoveWay way) {
  final name = switch (import.guildName) {
    final name? when name.isNotEmpty => name,
    _ => 'your ${way == MoveWay.slack ? 'workspace' : 'server'}',
  };
  return switch (import.state) {
    DiscordImportState.waiting => _permission(way, null),
    DiscordImportState.ready => MoveStepNow(
      MoveStage.start,
      way,
      title: 'Copy $name?',
      detail: way == MoveWay.slack
          ? 'Choose what to copy.'
          : 'The owner approved. Choose what to copy.',
    ),
    DiscordImportState.paused => MoveStepNow(
      MoveStage.copying,
      way,
      title: import.guildName == null
          ? 'The copy is paused'
          : '$name is paused',
    ),
    _ => MoveStepNow(MoveStage.copying, way, title: 'Copying $name'),
  };
}

MoveStepNow _here(DiscordImport last, MoveWay way) {
  final thing = way == MoveWay.slack ? 'workspace' : 'server';
  if (last.state != DiscordImportState.done) {
    return MoveStepNow(
      MoveStage.here,
      way,
      title: 'Part of your $thing is here',
      detail: 'The copy ended early. What is here stays.',
    );
  }
  final messages = last.report?.messages ?? last.progress.messages;
  final channels = last.report?.channels ?? last.progress.channelsDone;
  return MoveStepNow(
    MoveStage.here,
    way,
    title: 'Your $thing is here',
    detail:
        '${countOf(messages, 'message', 'messages')} in '
        '${countOf(channels, 'channel or thread', 'channels and threads')}.',
  );
}
