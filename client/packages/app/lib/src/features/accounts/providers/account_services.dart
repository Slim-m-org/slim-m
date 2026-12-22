// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What one container runs for its whole life, shown or not.
/// See docs/decisions/0068-multiple-servers-in-one-app.md.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../desktop/providers/desktop_call_notifier.dart';
import '../../../desktop/providers/desktop_spoken_confirm_notifier.dart';
import '../../../diagnostics/debug_log.dart' show debugLogProvider;
import '../../../diagnostics/debug_log_detail.dart';
import '../../../desktop/providers/desktop_message_notifier.dart';
import '../../../providers/direct_route_controller.dart';
import '../../../providers/providers.dart';
import '../../../push/providers/push_controller.dart';
import '../../messages/providers/retention_sweep.dart';
import 'account_providers.dart';
import 'account_slot.dart';
import '../../../providers/sync_controller.dart';
import '../../../providers/viewing_reporter.dart';
import '../../auth/providers/new_device_alert.dart';
import '../../channels/providers/channel_notification_overrides_controller.dart';
import '../../members/providers/activity_publisher.dart';
import '../../members/providers/presence_activity_reporter.dart';
import '../../screen_overlay/providers/screen_overlay_controller.dart';
import '../../voice/providers/call_restore.dart';
import '../../voice/providers/soundboard_player.dart';
import '../../voice/providers/voice_move_follower.dart';
import '../../voice/providers/voice_server_presence.dart';
import '../../voice/providers/voice_notice_controller.dart';
import '../../voice/providers/voice_notification_controller.dart';
import '../../members/providers/blocks_controller.dart';
import '../../settings/providers/notification_schedule_controller.dart';
import '../../settings/providers/notification_schedule_zone_sync.dart';
import '../../settings/providers/notification_sound_controller.dart';
import '../../voice/providers/hold_music_controller.dart';
import '../../voice/providers/hold_music_sync.dart';
import '../../voice/providers/jellyfin_credential_store.dart';
import '../../voice/providers/voice_controller.dart';
import '../../../providers/admin_providers.dart';

/// Brings up sync, push, notifications and the session-lifetime watchers the
/// home shell holds while it is mounted, so an account out of view keeps
/// receiving, counting unread and notifying.
void startAccountServices(ProviderContainer container) {
  container.read(syncControllerProvider);
  container.read(presenceActivityReporterProvider);
  container.read(pushControllerProvider);
  container.read(directRouteProvider);
  container.read(viewingReporterProvider);
  container.read(desktopMessageNotifierProvider);
  container.read(desktopCallNotifierProvider);
  container.read(desktopSpokenConfirmNotifierProvider);
  container.listen(blocksProvider, (_, _) {});
  container.listen(channelNotificationOverridesProvider, (_, _) {});
  container.listen(roleChangeWatcherProvider, (_, _) {});
  container.listen(timeoutExpiryWatcherProvider, (_, _) {});
  container.listen(notificationSoundControllerProvider, (_, _) {});
  container.listen(holdMusicControllerProvider, (_, _) {});
  container.listen(holdMusicSyncProvider, (_, _) {});
  container.listen(activityPublisherProvider, (_, _) {});
  container.listen(voiceMoveFollowerProvider, (_, _) {});
  container.listen(voiceServerPresenceProvider, (_, _) {});
  container.listen(soundboardPlayerProvider, (_, _) {});
  container.listen(voiceNoticeProvider, (_, _) {});
  container.listen(voiceNotificationProvider, (_, _) {});
  container.listen(screenOverlayControllerProvider, (_, _) {});
  container.listen(notificationScheduleProvider, (_, _) {});
  container.listen(notificationScheduleZoneSyncProvider, (_, _) {});
  container.listen(retentionSweepControllerProvider, (_, _) {});
  container.listen(callRestoreWatchProvider, (_, _) {});
  container.listen(debugLogDetailProvider, (_, _) {});
  container.listen(newDeviceAlertProvider, (_, _) {});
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

/// Push is unregistered before the session goes, or this device keeps waking
/// for an account that is no longer signed in on it.
///
/// A live call is left first for the same reason: nothing else would stop it
/// POSTing a heartbeat, on a cleared session, for the rest of the process's life.
///
/// [deleteTrial] ends a trial account instead, which has no password to ask for.
Future<void> signOutVia(ProviderReader read, {bool deleteTrial = false}) async {
  final userId = read(sessionProvider).tokens?.userId;
  await read(voiceControllerProvider.notifier).leave();
  await JellyfinCredentialStore(read(keyStoreProvider)).forgetAll(userId);
  await read(syncControllerProvider.notifier).stop();
  await unregisterPushVia(read);
  try {
    final client = read(apiProvider);
    await (deleteTrial ? client.deleteAccount() : client.logout());
  } on api.ApiException catch (error, stack) {
    api.reportFailure(api.LogTag.auth, 'sign out on the server', error, stack);
    // The session may already be gone; clear locally either way.
    read(sessionProvider).clear();
  }
  await read(debugLogProvider.notifier).erase();
}
