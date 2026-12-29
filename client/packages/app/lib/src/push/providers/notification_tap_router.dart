// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Opens the channel a push notification came from when somebody taps it.
///
/// Reported from real device use, as: tapping a notification "takes me to the
/// channel page but I have no idea where that message came from". It did not
/// take anyone anywhere - nothing in this client listened for a tap at all,
/// so the app simply resumed to whatever route it was last on, which is only
/// the right channel by coincidence.
///
/// The routing decision is [channelRouteForTap], a pure function, so what
/// this does with a tap can be tested without a router, a platform channel or
/// a device - none of which this project can drive for iOS. The provider is
/// the wiring around it and nothing else.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_platform/platform.dart';

import '../../features/accounts/providers/account_host.dart';
import '../../features/accounts/providers/account_providers.dart';
import '../../features/accounts/providers/notification_target.dart';
import 'push_channel_providers.dart' show localNotificationsProvider;
import '../../features/accounts/providers/account_slot.dart'
    show accountActiveProvider;
import '../../routing/routes.dart';
import '../../providers/providers.dart' show apiProvider, storeProvider;
import '../../routing/router.dart';
import 'package:slimm_api/api.dart'
    show AppLog, LogTag, SlimmApiDms, SlimmApiThreads;

/// The route a tap naming [channelId] should land on, or null for a tap
/// carrying nothing usable.
///
/// A thread gets no case of its own: a reply into a thread pushes under the
/// thread's own channel id, and [Routes.channel] renders a thread's transcript
/// exactly as `ChannelScreen` already does for one reached any other way.
///
/// Routed with `openChat`: a notification is about a message, so landing in
/// a voice channel means its chat, not its call. Without it the tap joined
/// the call - mic state and all - for someone who only meant to read.
String? channelRouteForTap(String? channelId) {
  if (channelId == null || channelId.isEmpty) return null;
  if (channelId == allMessagesTarget) return Routes.directMessages;
  return Routes.channel(channelId, openChat: true);
}

/// The direct messages screen goes over the current one, so its back returns there.
void _show(GoRouter router, String route) {
  if (route != Routes.directMessages) return router.go(route);
  final shown = router.routerDelegate.currentConfiguration.uri.path;
  if (shown != route) unawaited(router.push(route));
}

/// How long a tap waits for the servers to say which of them holds its place.
const tapOwnerLimit = Duration(seconds: 5);

/// Opens [channelId] on the account it belongs to, switching to it first.
///
/// [origin] names the account when the tap says so; a push carries only a
/// channel id, so otherwise the account whose local store knows the channel
/// wins, then the one whose server has it, and the one on screen is the
/// fallback.
Future<void> openChannelOnOwner(
  AccountHost host,
  String channelId, {
  String? origin,
}) async {
  final route = channelRouteForTap(channelId);
  if (route == null) return;
  final target =
      (origin == null ? null : host.runtimeFor(origin)) ??
      await _ownerOf(host, channelId) ??
      await _serverWith(host, channelId) ??
      host.active;
  if (target == null) return;
  final account = target.account;
  if (target != host.active && account != null) {
    await host.switchTo(account.origin);
  }
  _show(target.container.read(routerProvider), route);
}

Future<AccountRuntime?> _ownerOf(AccountHost host, String channelId) async {
  final candidates = [
    if (host.active != null) host.active!,
    ...host.accounts.where((r) => r != host.active),
  ];
  for (final runtime in candidates) {
    try {
      final store = await runtime.container.read(storeProvider.future);
      if (await store.channelRow(channelId) != null) return runtime;
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.push,
        "Could not open this account's data to find the channel; trying the next account",
        error,
        stack,
      );
    }
  }
  return null;
}

/// The signed-in account whose server has [channelId]: a thread, or a
/// conversation this device has not stored yet. Asked all at once, so one
/// server that does not answer holds nothing up.
Future<AccountRuntime?> _serverWith(AccountHost host, String channelId) {
  final asked = [
    for (final runtime in host.accounts)
      if (runtime.signedIn) runtime,
  ];
  // With one account there is nothing to choose between.
  if (channelId == allMessagesTarget || asked.length < 2) {
    return Future.value();
  }
  final found = Completer<AccountRuntime?>();
  var unanswered = asked.length;
  for (final runtime in asked) {
    unawaited(
      _serverHas(runtime, channelId).then((has) {
        unanswered--;
        if (found.isCompleted) return;
        if (has) {
          found.complete(runtime);
        } else if (unanswered == 0) {
          found.complete(null);
        }
      }),
    );
  }
  return found.future.timeout(tapOwnerLimit, onTimeout: () => null);
}

/// A thread is in no channel list, so its parent is asked for first.
Future<bool> _serverHas(AccountRuntime runtime, String channelId) async {
  try {
    final client = runtime.container.read(apiProvider);
    if ((await client.getThreadParent(channelId)).isThread) return true;
    if ((await client.listDirectMessages()).any(
      (dm) => dm.channelId == channelId,
    )) {
      return true;
    }
    return (await client.listChannels()).any((c) => c.id == channelId);
  } on Exception catch (error, stack) {
    AppLog.swallowed(
      LogTag.push,
      'Could not ask this server for the channel; another may have it',
      error,
      stack,
    );
    return false;
  }
}

/// Listens for notification taps and routes to the channel each came from.
///
/// Mounted by watching it from the app root. Two sources feed it and both are
/// needed: [NotificationTapChannel.takeInitial] for the tap that launched a
/// killed app, whose native-side delivery lands before Dart can hear it, and
/// [NotificationTapChannel.taps] for one arriving while the app is running.
///
/// Signed-out is deliberately not special-cased here. The router's own
/// redirect already sends anyone without a session to sign-in from wherever
/// they were pointed, so a second check in this file would be a second
/// authority over the same question.
final notificationTapRouterProvider = Provider<void>((ref) {
  final channel = ref.watch(notificationTapChannelProvider);

  void go(String? channelId, {String? origin}) {
    // The channel is shared by every account's container; only the one on screen acts on a tap.
    if (!ref.read(accountActiveProvider)) return;
    final route = channelRouteForTap(channelId);
    if (route == null) return;
    final host = ref.read(accountHostProvider);
    if (host == null) {
      _show(ref.read(routerProvider), route);
      return;
    }
    unawaited(openChannelOnOwner(host, channelId!, origin: origin));
  }

  final subscription = channel.taps.listen(go);
  ref.onDispose(subscription.cancel);

  unawaited(channel.takeInitial().then(go));
  unawaited(
    ref.read(localNotificationsProvider).launchPayload().then((payload) {
      final target = NotificationTarget.decode(payload);
      if (target != null) go(target.channelId, origin: target.origin);
    }),
  );
});

/// The platform seam, overridable in tests.
final notificationTapChannelProvider = Provider<NotificationTapChannel>((ref) {
  final channel = NotificationTapChannel();
  ref.onDispose(channel.dispose);
  return channel;
});
