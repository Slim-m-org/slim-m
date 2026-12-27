// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The copy of a Discord server or a Slack workspace into this Space: where it
/// stands, asked again while it can change by itself, and everything the
/// screens do to it.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../providers/providers.dart';
import '../../../providers/server_info.dart';
import 'move_server_news.dart' show latestImportOverviewProvider;
import 'move_server_words.dart' show originOf;

/// How often a copy that goes on is asked for; tests shrink it.
final moveServerPollIntervalProvider = Provider<Duration>(
  (ref) => const Duration(seconds: 2),
);

class _PollState {
  bool changing = false;
}

/// Outlives each refresh, so a failed one knows that a copy was going on.
final _pollStateProvider = Provider<_PollState>((ref) => _PollState());

/// Where the copy stands; null from a server that cannot copy. A failure ends
/// the asking here, and the screen's [AppAsyncView] takes it up again.
final discordImportProvider =
    FutureProvider.autoDispose<DiscordImportOverview?>((ref) async {
      Timer? timer;
      var disposed = false;
      ref.onDispose(() {
        disposed = true;
        timer?.cancel();
      });
      final poll = ref.read(_pollStateProvider);

      try {
        final overview = await ref.watch(apiProvider).getDiscordImport();
        poll.changing = changesByItself(overview);
        if (poll.changing && !disposed) {
          final interval = ref.read(moveServerPollIntervalProvider);
          timer = Timer(interval, ref.invalidateSelf);
        }
        return overview;
      } on NotFoundException catch (error, stack) {
        // A copy went on here a moment ago, so this is a fault on the way.
        if (poll.changing) rethrow;
        AppLog.swallowed(
          LogTag.ui,
          'This server cannot copy from elsewhere',
          error,
          stack,
        );
        return null;
      }
    });

/// Whether [overview] can change without anybody here doing something.
bool changesByItself(DiscordImportOverview overview) {
  final state = overview.import?.state;
  return state == DiscordImportState.waiting ||
      state == DiscordImportState.running ||
      removalGoesOn(overview) ||
      overview.gone.any((gone) => gone.isDeleting);
}

bool removalGoesOn(DiscordImportOverview overview) =>
    overview.removal != null && overview.removal!.finishedAt == null;

/// How often the channels are asked for while Discord still counts.
final moveServerCountIntervalProvider = Provider<Duration>(
  (ref) => const Duration(seconds: 5),
);

/// What can be chosen in the copy with this id, asked again until every
/// channel is counted. A refusal can be news about the copy itself, such as a
/// token Discord no longer takes.
final discordImportChannelsProvider = FutureProvider.autoDispose
    .family<List<DiscordImportChannel>, String>((ref, importId) async {
      var disposed = false;
      Timer? timer;
      ref.onDispose(() {
        disposed = true;
        timer?.cancel();
      });
      final List<DiscordImportChannel> channels;
      try {
        channels = await ref.watch(apiProvider).listDiscordImportChannels();
      } on ConflictException {
        if (!disposed) ref.invalidate(discordImportProvider);
        rethrow;
      }
      if (!disposed && channels.any((channel) => channel.isCounting)) {
        final interval = ref.read(moveServerCountIntervalProvider);
        timer = Timer(interval, ref.invalidateSelf);
      }
      return channels;
    });

/// Copied people nobody has claimed, by a part of their name.
final copiedPeopleProvider = FutureProvider.autoDispose
    .family<List<UserProfile>, String>(
      (ref, query) => ref
          .watch(apiProvider)
          .listImportedPeople(query: query, limit: 50, peopleOnly: true),
    );

/// Where somebody new here may find their own old messages from; null when
/// nobody waits to be claimed.
final copiedFromProvider = FutureProvider.autoDispose<ImportOrigin?>((
  ref,
) async {
  final info = await ref.watch(serverInfoProvider.future);
  final isClaimable =
      (info.capabilities?.contains(discordClaimCodes) ?? false) ||
      (info.capabilities?.contains(claimRequests) ?? false) ||
      (info.discordLinkEnabled ?? false) ||
      (info.slackLinkEnabled ?? false);
  if (!isClaimable) return null;
  final people = await ref
      .watch(apiProvider)
      .listImportedPeople(limit: 1, peopleOnly: true);
  return people.isEmpty ? null : originOf(people.first);
});

/// Whether linking an account at [ImportOrigin] is possible here, which claims
/// what was copied from it. False until the server said so.
final linkingOfferedProvider = Provider.family<bool, ImportOrigin>((
  ref,
  origin,
) {
  final server = ref.watch(serverInfoProvider).valueOrNull;
  return switch (origin) {
        ImportOrigin.discord => server?.discordLinkEnabled,
        ImportOrigin.slack => server?.slackLinkEnabled,
      } ??
      false;
});

/// Whether this server hands out codes for claiming a copied account.
final claimCodesOfferedProvider = Provider<bool>(
  (ref) =>
      ref
          .watch(serverInfoProvider)
          .valueOrNull
          ?.capabilities
          ?.contains(discordClaimCodes) ??
      false,
);

/// Discord refused the token of a copy that is not over.
bool wantsAnotherToken(DiscordImport? import) =>
    import != null &&
    !import.state.isOver &&
    import.problemCode == DiscordImport.tokenRefused;

/// A role from Discord that waits to be given to a member.
typedef HeldBackRole = ({String userId, String roleId});

/// The writes; each leaves [discordImportProvider] to be asked again.
class MoveServerActions {
  const MoveServerActions(this._ref);

  final Ref _ref;

  SlimmApi get _api => _ref.read(apiProvider);

  Future<T> _then<T>(Future<T> write) async {
    try {
      return await write;
    } finally {
      _ref.invalidate(discordImportProvider);
      _ref.invalidate(latestImportOverviewProvider);
    }
  }

  Future<void> begin(String token) =>
      _then(_api.beginDiscordImport(token: token));

  /// Announces the export of a Slack workspace.
  Future<DiscordImport> beginSlack(String fileName, int size) =>
      _then(_api.beginSlackImport(fileName: fileName, size: size));

  Future<void> sendSlack(
    DiscordImport import,
    UploadSource source, {
    required UploadCancelToken cancel,
    required void Function(int sent) onProgress,
    required void Function(bool retrying) onRetrying,
  }) => _then(
    _api.sendSlackExport(
      import,
      source,
      cancel: cancel,
      onProgress: onProgress,
      onRetrying: onRetrying,
    ),
  );

  Future<void> replaceToken(String token) async {
    await _then(_api.replaceDiscordImportToken(token));
    _ref.invalidate(discordImportChannelsProvider);
  }

  Future<void> newCode() => _then(_api.renewDiscordImportCode());

  Future<void> start(DiscordImportOptions options) =>
      _then(_api.startDiscordImport(options));

  Future<void> resume() => _then(_api.startDiscordImport());

  Future<void> pause() => _then(_api.pauseDiscordImport());

  Future<void> cancel() => _then(_api.cancelDiscordImport());

  Future<void> remove(String guildName) =>
      _then(_api.removeDiscordImport(guildName));

  Future<void> answerGone(DiscordImportGone gone, {required bool delete}) =>
      _then(
        _api.answerDiscordImportGone(
          gone.channelId,
          question: gone.question,
          delete: delete,
        ),
      );

  Future<void> showNames(bool shown) =>
      _then(_api.setDiscordImportNames(shown: shown));

  Future<void> giveRole({required String userId, required String roleId}) =>
      _then(_api.assignRole(userId: userId, roleId: roleId));

  /// Gives each of [gifts] in turn, waiting where the server asks for it. A
  /// gift that is refused does not hold up the others; answers how many were
  /// given and the first failure.
  Future<({int given, ApiException? failure})> giveRoles(
    List<HeldBackRole> gifts,
  ) => _then(_giveEach(_api, gifts));

  static Future<({int given, ApiException? failure})> _giveEach(
    SlimmApi api,
    List<HeldBackRole> gifts,
  ) async {
    var given = 0;
    ApiException? failure;
    for (final gift in gifts) {
      try {
        await _patiently(
          () => api.assignRole(userId: gift.userId, roleId: gift.roleId),
        );
        given++;
      } on ApiException catch (error) {
        failure ??= error;
        final isAboutThisOne =
            error is ForbiddenException ||
            error is NotFoundException ||
            error is BadRequestException;
        if (!isAboutThisOne) break;
      }
    }
    return (given: given, failure: failure);
  }

  static Future<void> _patiently(Future<void> Function() send) async {
    for (var attempt = 1; ; attempt++) {
      try {
        return await send();
      } on RateLimitedException catch (error) {
        if (attempt == 5) rethrow;
        await Future<void>.delayed(
          error.retryAfter ?? const Duration(seconds: 2),
        );
      }
    }
  }

  Future<void> erasePerson(String userId) =>
      _then(_api.eraseDiscordImportPerson(userId));

  Future<ResetCodeIssued> issueClaimCode(
    String userId, {
    required String password,
  }) => _api.issueDiscordClaimCode(userId, password: password);

  Future<DiscordClaimPreview> lookUpClaim(String code) =>
      _api.lookUpDiscordClaim(code);

  Future<DiscordClaim> claim(String code) => _api.claimDiscordPerson(code);
}

final moveServerActionsProvider = Provider<MoveServerActions>(
  MoveServerActions.new,
);
