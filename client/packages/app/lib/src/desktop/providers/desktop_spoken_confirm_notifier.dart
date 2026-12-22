// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Desktop-only: tells a moderator a spoken kick or timeout is waiting for an
/// answer when they cannot see the card, because the app is behind another
/// window or a game fills the screen (decision 0113).
///
/// The card never raises the window, so this is the only thing that reaches
/// someone in a full-screen game. It uses the calls channel, whose critical
/// urgency is what KDE shows over a full-screen window, and its own id so it
/// can be taken down without removing a ring. The text names nobody.
library;

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_platform/platform.dart';

import '../../features/accounts/providers/account_slot.dart';
import '../../features/accounts/providers/notification_target.dart';
import '../../features/modules/providers/running_game.dart';
import '../../features/voice/providers/spoken_confirm.dart';
import '../../providers/app_lifecycle.dart';
import '../../push/providers/push_controller.dart';

/// Channel ids are 1 to 5 and message previews start at 1000.
const spokenConfirmAlertId = 20;

/// At most one alert in this long, however many orders are spoken.
const spokenConfirmAlertEvery = Duration(minutes: 1);

const ejectAlertText = 'Choose who to eject from your call.';
const timeOutAlertText = 'Choose who to time out.';

final desktopSpokenConfirmNotifierProvider = Provider<void>((ref) {
  if (!isDesktopHost) return;
  final notifications = ref.read(localNotificationsProvider);
  final taskbar = ref.read(taskbarAttentionProvider);
  DateTime? lastAt;
  var up = false;

  void takeDown() {
    if (!up) return;
    up = false;
    unawaited(notifications.cancelShown({spokenConfirmAlertId}));
    unawaited(taskbar.stop());
  }

  bool covered() =>
      ref.read(runningGameProvider)?.size == GameSize.full ||
      !ref.read(accountActiveProvider);

  void takeDownWhenSeen() {
    if (ref.read(appFocusedProvider) && !covered()) takeDown();
  }

  ref.onDispose(takeDown);

  ref.listen(spokenConfirmProvider, (previous, next) {
    final request = next.request;
    if (request == null || request.candidates.isEmpty) return takeDown();
    if (previous?.serial == next.serial) return;
    if (ref.read(appFocusedProvider) && !covered()) return;
    final now = clock.now();
    final last = lastAt;
    if (last != null && now.difference(last) < spokenConfirmAlertEvery) return;
    lastAt = now;
    up = true;
    final eject = request.action == api.VoiceCommandAction.eject;
    final origin = ref.read(accountSlotProvider)?.account?.origin;
    // A click must reach the account that holds the card, not the one on screen.
    final payload = ref.read(accountActiveProvider) || origin == null
        ? null
        : NotificationTarget(
            origin: origin,
            channelId: request.channelId,
          ).encode();
    unawaited(
      notifications.show(
        eject ? ejectAlertText : timeOutAlertText,
        channel: LocalAlertChannel.calls,
        id: spokenConfirmAlertId,
        payload: payload,
      ),
    );
    unawaited(taskbar.flash());
  });

  ref.listen(appFocusedProvider, (_, _) => takeDownWhenSeen());
  ref.listen(
    runningGameProvider.select((g) => g?.size),
    (_, _) => takeDownWhenSeen(),
  );
  ref.listen(accountActiveProvider, (_, _) => takeDownWhenSeen());
});
