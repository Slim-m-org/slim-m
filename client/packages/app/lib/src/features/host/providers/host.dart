// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What whoever hosts this Space does for its owner, and everything the
/// screens ask of them. The app talks to its own server only.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../providers/admin_providers.dart';
import '../../../providers/live_events.dart';
import '../../../providers/providers.dart';
import '../../../providers/server_info.dart';
import '../../../providers/session_scope.dart';

/// Whether this is the app of a phone, which shows no plan and no way to one.
final phoneAppProvider = Provider<bool>(
  (ref) =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS),
);

/// How often the host is asked while a page about it is open; tests shrink it.
typedef HostPace = ({Duration trip, Duration change});

final hostPaceProvider = Provider<HostPace>(
  (ref) =>
      (trip: const Duration(seconds: 2), change: const Duration(seconds: 5)),
);

/// How long a way to Discord stays open there.
const _tripLasts = Duration(minutes: 30);

/// Where things stand with the host: null without one, and for everybody but
/// the owner.
final hostProvider = AsyncNotifierProvider.autoDispose<HostController, Host?>(
  HostController.new,
);

class HostController extends AutoDisposeAsyncNotifier<Host?> {
  /// Counts what was asked, so an answer that was overtaken says nothing.
  int _asked = 0;

  /// The way to Discord nobody came back from yet, and how the last one ended.
  ({DateTime left, HostTrip? before})? _trip;

  SlimmApi get _api => ref.read(apiProvider);

  @override
  Future<Host?> build() async {
    followSession(ref);
    ref.onDispose(() => _asked++);
    final isOwner = ref.watch(
      roleLadderProvider.select((ladder) => ladder.isOwner),
    );
    if (!isOwner || !ref.watch(managedServerProvider)) return null;
    followLive(ref, (event) => event is HostChanged);
    try {
      return await ref.watch(apiProvider).getHost();
    } on NotFoundException catch (error, stack) {
      AppLog.swallowed(LogTag.ui, 'Nobody hosts this Space', error, stack);
      return null;
    }
  }

  bool get isTripOut {
    final trip = _trip;
    return trip != null && DateTime.now().difference(trip.left) < _tripLasts;
  }

  /// Asks again and keeps what is known when nobody answers.
  Future<void> refresh() async {
    try {
      await _say(_api.getHost());
    } on ApiException catch (error, stack) {
      AppLog.swallowed(LogTag.ui, 'ask the host again', error, stack);
    }
  }

  Future<void> _say(Future<Host> answer) async {
    final mine = ++_asked;
    final host = await answer;
    if (mine != _asked) return;
    final trip = _trip;
    if (trip != null && host.trip != null && host.trip != trip.before) {
      _trip = null;
    } else if (trip != null && host.trip == null) {
      _trip = (left: trip.left, before: null);
    }
    state = AsyncData(host.orLastKnown(state.valueOrNull));
  }

  /// The page at Discord to open for [purpose].
  Future<String> startTrip(HostTripFor purpose, {String? text}) async {
    final before = state.valueOrNull?.trip;
    final page = await _api.startHostTrip(purpose, text: text);
    _trip = (left: DateTime.now(), before: before);
    await refresh();
    return page.url;
  }

  Future<HostPage> openPage({required String password, String? code}) =>
      _api.openHostPage(password: password, code: code);

  Future<void> choose(HostServer server) =>
      _say(_api.chooseHostServer(server.guild));

  Future<void> letGo() => _say(_api.letHostServerGo());

  Future<void> askOwner() => _say(_api.askDiscordOwner());

  Future<void> start(HostFiles files, {bool optimizeFiles = false}) =>
      _say(_api.startHostCopy(files, optimizeFiles: optimizeFiles));

  Future<void> look() => _say(_api.lookHostAgain());

  Future<void> answerPerson({
    required bool isMe,
    String? which,
    String? password,
  }) =>
      _say(_api.answerHostPerson(isMe: isMe, which: which, password: password));

  Future<void> removeWayBack({required String password}) =>
      _say(_api.removeHostWayBack(password: password));

  Future<void> answerReset({required bool isMe}) async {
    await _api.answerHostReset(isMe: isMe);
    await refresh();
  }
}

/// How long until the host may have something new, or null when only a person
/// changes anything.
Duration? hostWait(Host? host, HostPace pace, {required bool isTripOut}) {
  if (host == null) return null;
  if (isTripOut) return pace.trip;
  final move = host.move;
  final changes = switch (move?.state) {
    null || HostMoveState.refused => host.ask != null,
    HostMoveState.asked || HostMoveState.chosen => true,
    _ => move!.leftAt == null,
  };
  final isPosting = host.post?.state == 'posting';
  return changes || isPosting || host.isAway ? pace.change : null;
}

/// Keeps [hostProvider] fresh for as long as somebody watches this.
final hostFollowProvider = Provider.autoDispose<void>((ref) {
  final follower = _Follower(ref);
  ref.onDispose(follower.stop);
  ref.listen(hostProvider, (_, _) => follower.arm(), fireImmediately: true);
});

class _Follower {
  _Follower(this._ref);

  final Ref _ref;
  Timer? _timer;
  bool _isOver = false;

  void arm() {
    if (_isOver) return;
    final host = _ref.read(hostProvider.notifier);
    final wait = hostWait(
      _ref.read(hostProvider).valueOrNull,
      _ref.read(hostPaceProvider),
      isTripOut: host.isTripOut,
    );
    _timer?.cancel();
    if (wait == null) return;
    _timer = Timer(wait, () => unawaited(host.refresh().whenComplete(arm)));
  }

  void stop() {
    _isOver = true;
    _timer?.cancel();
  }
}
