// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Shows the server's `voice.notice` frames (decision 0107): a banner while the app is in front,
/// an OS notification on a desktop whose window is not.
///
/// The server already applied the opt-in, the time limit and every exclusion, so this only
/// decides where to show it. A phone in the background is woken by the push instead.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_platform/platform.dart';

import '../../members/providers/user_profiles.dart';
import '../../members/providers/person_name.dart';
import '../../accounts/providers/account_slot.dart';
import '../../accounts/providers/notification_target.dart';
import '../../channels/providers/channel_notification_name.dart';
import '../../members/providers/member_presence.dart';
import '../../../providers/app_lifecycle.dart';
import '../../../providers/live_events.dart';
import '../../../providers/providers.dart';
import '../../../push/providers/push_controller.dart';

/// How long the banner stays up unless it is answered.
const voiceNoticeBannerDuration = Duration(seconds: 12);

/// What the banner and the notification say.
String voiceNoticeText(
  api.VoiceActivity activity,
  String actor,
  String channel,
) => switch (activity) {
  api.VoiceActivity.callStarted => '$actor started a call in #$channel',
  api.VoiceActivity.joined => '$actor joined #$channel',
  api.VoiceActivity.streaming => '$actor is streaming in #$channel',
};

class VoiceNoticeItem {
  const VoiceNoticeItem({required this.channelId, required this.text});

  final String channelId;
  final String text;
}

class VoiceNoticeController extends Notifier<VoiceNoticeItem?> {
  var _disposed = false;
  Timer? _timer;

  @override
  VoiceNoticeItem? build() {
    final sub = ref.read(liveEventsProvider).listen(_onEvent);
    ref.onDispose(() {
      _disposed = true;
      _timer?.cancel();
      unawaited(sub.cancel());
    });
    return null;
  }

  void _onEvent(api.ServerEvent event) {
    if (event is api.VoiceNotice) unawaited(_show(event));
  }

  Future<void> _show(api.VoiceNotice notice) async {
    final text = await _textFor(notice);
    if (_disposed) return;
    final foreground =
        ref.read(appFocusedProvider) && ref.read(accountActiveProvider);
    if (foreground) {
      _timer?.cancel();
      state = VoiceNoticeItem(channelId: notice.channelId, text: text);
      _timer = Timer(voiceNoticeBannerDuration, dismiss);
    } else if (isDesktopHost) {
      _notifyDesktop(notice.channelId, text);
    }
  }

  Future<String> _textFor(api.VoiceNotice notice) async {
    var actor = unnamedPerson;
    var channel = 'voice';
    try {
      final members = await ref.read(membersProvider.future);
      final match = members.where((m) => m.id == notice.actorId);
      if (match.isNotEmpty) {
        actor = match.first.displayName;
      } else {
        // Not on the roster: either they left, or the account is gone.
        final profile = await ref.read(
          userProfileProvider(notice.actorId).future,
        );
        actor = profile?.displayName ?? deletedUserName;
      }
      final store = await ref.read(storeProvider.future);
      final row = await store.channelRow(notice.channelId);
      if (row != null) channel = await notificationChannelName(store, row);
    } catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.ui,
        'A voice notice could not name who or where; showing it plainly',
        error,
        stack,
      );
    }
    return voiceNoticeText(notice.activity, actor, channel);
  }

  void _notifyDesktop(String channelId, String text) {
    final origin = ref.read(accountSlotProvider)?.account?.origin;
    final payload = origin == null
        ? null
        : NotificationTarget(origin: origin, channelId: channelId).encode();
    // Fire-and-forget: a failed notification must never break event handling.
    unawaited(
      ref
          .read(localNotificationsProvider)
          .show(text, channel: LocalAlertChannel.voice, payload: payload),
    );
  }

  void dismiss() {
    _timer?.cancel();
    if (!_disposed) state = null;
  }
}

final voiceNoticeProvider =
    NotifierProvider<VoiceNoticeController, VoiceNoticeItem?>(
      VoiceNoticeController.new,
    );
