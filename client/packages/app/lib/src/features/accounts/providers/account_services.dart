// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What one container runs for its whole life, shown or not.
/// See docs/decisions/0068-multiple-servers-in-one-app.md.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../desktop/providers/call_audio_priority.dart';
import '../../../desktop/providers/desktop_call_notifier.dart';
import '../../../desktop/providers/desktop_spoken_confirm_notifier.dart';
import '../../../diagnostics/debug_log_detail.dart';
import '../../../diagnostics/step_trail.dart';
import '../../../desktop/providers/desktop_message_notifier.dart';
import '../../../providers/direct_route_controller.dart';
import '../../../providers/providers.dart';
import '../../../push/providers/push_controller.dart';
import '../../messages/providers/retention_sweep.dart';
import 'account_providers.dart';
import 'account_runtime.dart';
import 'account_screens.dart';
import 'account_slot.dart';
import 'person_departure.dart';
import '../../../providers/sync_controller.dart';
import '../../../providers/viewing_reporter.dart';
import '../../../providers/web_session.dart';
import '../../auth/providers/new_device_alert.dart';
import '../../auth/providers/pending_sign_outs.dart';
import '../../auth/providers/server_identity_recheck.dart';
import '../../auth/providers/session_ended.dart';
import '../../channels/providers/channel_notification_overrides_controller.dart';
import '../../members/providers/activity_publisher.dart';
import '../../members/providers/presence_activity_reporter.dart';
import '../../members/providers/profile_copy_controller.dart'
    show heldPicturesProvider;
import '../../screen_overlay/providers/screen_overlay_controller.dart';
import '../../voice/providers/call_restore.dart';
import '../../voice/providers/soundboard_player.dart';
import '../../voice/providers/own_hand.dart';
import '../../voice/providers/voice_move_follower.dart';
import '../../voice/providers/voice_server_presence.dart';
import '../../voice/providers/voice_notice_controller.dart';
import '../../voice/providers/voice_notification_controller.dart';
import '../../members/providers/blocks_controller.dart';
import '../../space_list/providers/space_list_providers.dart';
import '../../settings/providers/notification_schedule_controller.dart';
import '../../settings/providers/notification_schedule_zone_sync.dart';
import '../../settings/providers/notification_sound_controller.dart';
import '../../voice/providers/hold_music_controller.dart';
import '../../voice/providers/hold_music_sync.dart';
import '../../voice/providers/voice_controller.dart';
import '../../../providers/admin_providers.dart';
import '../../messages/providers/saved_messages_controller.dart';

/// Brings up sync, push, notifications and the session-lifetime watchers the
/// home shell holds while it is mounted, so an account out of view keeps
/// receiving, counting unread and notifying.
void startAccountServices(ProviderContainer container) {
  container.read(syncControllerProvider);
  container.read(presenceActivityReporterProvider);
  container.read(pushControllerProvider);
  container.read(directRouteProvider);
  container.read(viewingReporterProvider);
  container.read(accountScreensProvider);
  container.read(desktopMessageNotifierProvider);
  container.read(desktopCallNotifierProvider);
  container.read(callAudioPriorityProvider);
  container.read(desktopSpokenConfirmNotifierProvider);
  container.listen(blocksProvider, (_, _) {});
  container.listen(savedCopyKeeperProvider, (_, _) {});
  container.listen(channelNotificationOverridesProvider, (_, _) {});
  container.listen(roleChangeWatcherProvider, (_, _) {});
  container.listen(timeoutExpiryWatcherProvider, (_, _) {});
  container.listen(notificationSoundControllerProvider, (_, _) {});
  container.listen(holdMusicControllerProvider, (_, _) {});
  container.listen(holdMusicSyncProvider, (_, _) {});
  container.listen(activityPublisherProvider, (_, _) {});
  container.listen(voiceMoveFollowerProvider, (_, _) {});
  container.listen(voiceServerPresenceProvider, (_, _) {});
  container.listen(ownHandProvider, (_, _) {});
  container.listen(soundboardPlayerProvider, (_, _) {});
  container.listen(voiceNoticeProvider, (_, _) {});
  container.listen(voiceNotificationProvider, (_, _) {});
  container.listen(screenOverlayControllerProvider, (_, _) {});
  container.listen(notificationScheduleProvider, (_, _) {});
  container.listen(notificationScheduleZoneSyncProvider, (_, _) {});
  container.listen(retentionSweepControllerProvider, (_, _) {});
  container.listen(callRestoreWatchProvider, (_, _) {});
  container.listen(debugLogDetailProvider, (_, _) {});
  container.listen(stepTrailProvider, (_, _) {});
  container.listen(newDeviceAlertProvider, (_, _) {});
  container.listen(sessionEndedProvider, (_, _) {});
  container.listen(personDepartureProvider, (_, _) {});
  container.listen(rememberUsernameProvider, (_, _) {});
  container.listen(spaceListWatchProvider, (_, _) {});
  container.listen(heldPicturesProvider, (_, _) {});
  // Only a browser signs out in a way it cannot finish alone.
  if (container.read(webPageProvider) != null) {
    container.read(pendingSignOutsProvider).start();
  }
  unawaited(container.read(offScreenCallRestoreProvider)());
}

/// Reads a provider; both a [WidgetRef] and a [ProviderContainer] offer it.
typedef ProviderReader = T Function<T>(ProviderListenable<T> provider);

/// Whether another signed-in account on this device still needs the device-wide push key.
bool otherAccountNeedsPushKey(ProviderReader read) =>
    read(
      accountHostProvider,
    )?.otherAccountSignedIn(read(accountSlotProvider)) ??
    false;

/// Unregisters this account's push, keeping the device-wide key while another account still uses it.
Future<void> unregisterPushVia(ProviderReader read) => read(
  pushControllerProvider.notifier,
).unregister(keepDeviceKey: otherAccountNeedsPushKey(read));

/// Nothing in a push envelope names its account, so the key is all that stops this phone
/// showing a signed-out person's messages while their server still sends them.
/// The accounts still signed in get a new one.
Future<void> replaceDevicePushKey(ProviderReader read) async {
  final own = read(accountSlotProvider);
  final others = [
    for (final r in read(accountHostProvider)?.runtimes ?? <AccountRuntime>[])
      if (r.slot != own && r.signedIn) r.container,
  ];
  await read(pushControllerProvider.notifier).dropDeviceKey();
  for (final other in others) {
    other.read(pushControllerProvider.notifier).registerAgain();
  }
}

/// Push is unregistered before the session goes, or this device keeps waking
/// for an account that is no longer signed in on it.
///
/// A live call is left first for the same reason: nothing else would stop it
/// POSTing a heartbeat, on a cleared session, for the rest of the process's life.
///
/// [deleteTrial] ends a trial account instead, which has no password to ask for.
/// Nobody can sign back in to one, so a deletion the server did not confirm
/// leaves the person signed in, and this answers false.
///
/// The server is waited on for [signOutDeadline] at most, then the person is signed out here regardless.
///
/// A server whose key changed is not talked to: its identity gate would hold
/// every call until somebody chose, so the session is cleared here instead.
/// That includes a mismatch found while the calls are already waiting.
/// [end] is [api.SessionEnd.signInAgain] when the same person means to come straight back.
Future<bool> signOutVia(
  ProviderReader read, {
  bool deleteTrial = false,
  api.SessionEnd end = api.SessionEnd.byUser,
}) async {
  final session = read(sessionProvider)..endingAs = end;
  final userId = session.tokens?.userId;
  final outOfTime = Completer<void>();
  final deadline = Timer(signOutDeadline, outOfTime.complete);
  final ended = _EndOnServer(read, deleteTrial: deleteTrial, end: end);
  try {
    // Both at once, so a stop abandoned here can never land after the next sign-in has started.
    final left = read(voiceControllerProvider.notifier).leave();
    final stopped = read(syncControllerProvider.notifier).stop();
    await Future.wait([left, stopped]).timeout(
      _teardownWait,
      onTimeout: () {
        api.AppLog.warning(
          api.LogTag.auth,
          'Sign-out stopped waiting for the call and the connection to close',
        );
        return const [];
      },
    );
    final answer = _mismatchedHere(read)
        ? _End.mismatched
        : await ended.run(outOfTime.future);
    if (deleteTrial && !ended.over) {
      ended.abandon();
      unawaited(read(syncControllerProvider.notifier).start());
      unawaited(read(pushControllerProvider.notifier).register());
      return false;
    }
    if (answer != _End.answered) {
      ended.abandon();
      if (answer == _End.outOfTime) await ended.rememberUnfinished();
      await read(
        pushControllerProvider.notifier,
      ).forgetLocally(keepDeviceKey: otherAccountNeedsPushKey(read));
      read(sessionProvider).clear(end: end);
    }
  } finally {
    deadline.cancel();
    session.endingAs = null;
  }
  if (!ended.confirmed && otherAccountNeedsPushKey(read)) {
    await replaceDevicePushKey(read);
  }
  await forgetPersonOnDevice(
    read,
    userId,
    returning: end == api.SessionEnd.signInAgain,
  );
  return true;
}

/// [signOutVia] for the account [read] belongs to, then on to another listed one, as from the switcher.
Future<bool> signOutHere(ProviderReader read, {bool deleteTrial = false}) {
  final host = read(accountHostProvider);
  final origin = read(accountSlotProvider)?.account?.origin;
  if (host == null || origin == null) {
    return signOutVia(read, deleteTrial: deleteTrial);
  }
  return host.signOut(origin, deleteTrial: deleteTrial);
}

/// Takes a deleted account off the list, when there is another to move to.
Future<void> unlistHere(ProviderReader read) async {
  final host = read(accountHostProvider);
  final origin = read(accountSlotProvider)?.account?.origin;
  if (host == null || origin == null || host.accounts.length < 2) return;
  await host.removeAccount(origin);
}

/// The whole of a sign-out's wait on the server, three requests one after another.
///
/// Ten seconds lets a slow phone link finish them; past it a person takes the button to have done nothing.
const signOutDeadline = Duration(seconds: 10);

/// Teardown and each request before the logout get this much, so the logout is always sent with time left.
const _teardownWait = Duration(seconds: 2);

/// The last Space's answer is still readable while the new one is being asked.
bool _mismatchedHere(ProviderReader read) =>
    read(
      serverIdentityChangeProvider,
    ).valueOrNull?.concerns(read(serverUrlProvider)) ??
    false;

enum _End { answered, mismatched, outOfTime }

/// Ending the session on the server, which can be given up on between its calls.
class _EndOnServer {
  _EndOnServer(this._read, {required this.deleteTrial, required this.end});

  final ProviderReader _read;
  final bool deleteTrial;
  final api.SessionEnd end;
  bool _abandoned = false;
  Future<void>? _giveUp;

  /// Whether the server is known to have ended the session, and with it the push registration.
  bool confirmed = false;

  /// Whether nothing is left to end: [confirmed], or the server had ended the session before.
  bool get over => confirmed || !_read(sessionProvider).isSignedIn;

  /// Stops the calls that have not started; one already held by the identity gate carries on alone.
  void abandon() => _abandoned = true;

  /// Talks to the server until it has answered, its key is found changed, or [outOfTime] completes.
  Future<_End> run(Future<void> outOfTime) async {
    _giveUp = outOfTime;
    final mismatch = Completer<void>();
    final watch = Timer.periodic(_mismatchPoll, (_) {
      if (_mismatchedHere(_read) && !mismatch.isCompleted) {
        mismatch.complete();
      }
    });
    try {
      return await Future.any([
        _run().then((_) => _End.answered, onError: _afterAbandon),
        mismatch.future.then((_) => _End.mismatched),
        outOfTime.then((_) => _End.outOfTime),
      ]);
    } finally {
      watch.cancel();
    }
  }

  _End _afterAbandon(Object error, StackTrace stack) {
    if (!_abandoned) Error.throwWithStackTrace(error, stack);
    api.AppLog.swallowed(
      api.LogTag.auth,
      'A held sign-out call failed after it was given up on',
      error,
      stack,
    );
    return _End.outOfTime;
  }

  Future<void> _run() async {
    await unregisterPushVia(_read);
    if (_abandoned) return;
    final client = _read(apiProvider);
    // The upload sessions go while the token still can; afterwards it cannot.
    await client.discardOpenUploads(timeout: _teardownWait);
    if (_abandoned) return;
    try {
      // Only a browser's late reply can harm, by removing the cookie of the next sign-in.
      await (deleteTrial
          ? client.deleteAccount()
          : client.logout(abort: client.webSession ? _giveUp : null, end: end));
      confirmed = true;
    } on api.ApiException catch (error, stack) {
      api.reportFailure(
        api.LogTag.auth,
        'sign out on the server',
        error,
        stack,
      );
      // Given up on already: the session here may by now be somebody else's.
      if (_abandoned) return;
      // Only a server that said the sign-in is over has ended it; any other 401 leaves it alive there.
      confirmed =
          error is api.UnauthorizedException &&
          !_read(sessionProvider).isSignedIn;
      if (deleteTrial) return;
      if (!confirmed) await rememberUnfinished();
      // The session may already be gone; clear locally either way.
      _read(sessionProvider).clear(end: end);
    }
  }

  /// A browser's refresh token is in a cookie only the server can take back, so clearing here ends nothing there.
  Future<void> rememberUnfinished() async {
    final tokens = _read(sessionProvider).tokens;
    if (tokens == null || tokens.carriesRefreshToken) return;
    if (_read(webSessionModeProvider) != WebSessionMode.cookie) return;
    await _read(
      pendingSignOutsProvider,
    ).record(_read(serverUrlProvider), tokens.userId);
  }
}

const _mismatchPoll = Duration(milliseconds: 100);
