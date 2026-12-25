// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Turns an incoming data-only FCM message into a local notification on
/// Android: the sealed preview when this device can open one, else a fixed,
/// content-free line, whenever the app is backgrounded or not
/// running at all - never while it is in the foreground, see
/// [firebaseMessagingBackgroundHandler]'s doc for why. A `call` kind gets
/// Android's incoming-call notification (`CallNotifications`) instead; every
/// other alerting kind gets the plain one (`LocalNotifications`).
///
/// The relay never sends a `notification` field for Android (see
/// `slim-m-relay/internal/fcm/fcm.go`), so nothing shows up on its own; this
/// file is what builds it. This runs in FCM's own background isolate - a
/// fresh Dart VM with no widget tree, no Riverpod container, no signed-in
/// session, nothing but what this file constructs for itself - so nothing
/// here may depend on `providers.dart` or any other app state.
library;

import 'dart:convert';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:slimm_platform/platform.dart';

import '../features/accounts/providers/notification_target.dart';
import '../ids.dart';

/// Mirrors the relay's own `genericAlert` map (see
/// `slim-m-relay/internal/apns/apns.go`): only the kinds a person should
/// actually be alerted about get a fixed, sender-and-content-free line.
/// "call" rings through its own path (below), "call_end" stops that ring,
/// and "wake" is a deliberately silent background sync hint - none of them
/// show a plain alert here, exactly as on iOS.
///
/// The text and the [LocalAlertChannel] it posts through are one record per
/// kind, not two parallel maps: a second map keyed the same way is exactly
/// the shape that has drifted before in this project (the role-name and
/// mention-charset rules), and a record makes "these two facts
/// belong to the same kind" true by construction rather than by convention.
const _genericAlerts = <String, ({String text, LocalAlertChannel channel})>{
  'message': (text: 'New message', channel: LocalAlertChannel.messages),
  'mention': (text: 'You were mentioned', channel: LocalAlertChannel.mentions),
  'security': (
    text: 'New sign-in to your account',
    channel: LocalAlertChannel.security,
  ),
  'voice': (text: 'Voice channel activity', channel: LocalAlertChannel.voice),
  'admin_alert': (text: 'Server alert', channel: LocalAlertChannel.security),
};

/// The fixed, content-free text to show for a push of this `kind`, or null
/// if `kind` should stay silent (or is missing/unrecognised, which the same
/// way forward). A plain function, rather than inlined where it is used, so
/// the kind-to-text mapping has a unit test that needs neither a plugin nor
/// an Android device.
String? genericAlertTextFor(String? kind) => _genericAlerts[kind]?.text;

/// The Android channel [genericAlertTextFor]'s line should post through for
/// this `kind`, or null alongside it for the same reasons. Its own function
/// rather than folded into [actionFor] so a kind routed to the wrong
/// channel fails a test naming exactly that, not just a broader assertion
/// on the whole [PushAction].
LocalAlertChannel? genericAlertChannelFor(String? kind) =>
    _genericAlerts[kind]?.channel;

/// The caller name shown when a `call` push does not name one - the content-
/// free envelope carries none today, so this is the honest label rather than
/// a guess, matching `VoipCallHandler.unknownCaller` on iOS.
const unknownCaller = 'Incoming call';

/// The caller name to show for a `call` push's [data], distinguishing a
/// present-but-unusable field from a genuinely missing one exactly as
/// [callIdFor] does, so garbage input degrades to [unknownCaller] rather
/// than throwing out of the background isolate.
String callerNameFor(Map<String, dynamic> data) {
  final raw = data['caller'];
  return raw is String && raw.isNotEmpty ? raw : unknownCaller;
}

/// The call identity to show the notification under: [data]'s own `call_id`
/// when it is a usable string, so a repeat push for the same call replaces
/// the notification already on screen rather than stacking a second one, and
/// a freshly generated id otherwise - never a dropped call, mirroring
/// `VoipCallHandler.callId(from:)`'s same fallback on iOS.
String callIdFor(Map<String, dynamic> data) {
  final raw = data['call_id'];
  return raw is String && raw.isNotEmpty ? raw : newMessageId();
}

/// The incoming-call action for [data], taking the caller and ring id from
/// the sealed envelope in `payload` and keeping [actionFor]'s fallbacks
/// whenever it does not open.
Future<PushActionIncomingCall> incomingCallFor(
  Map<String, dynamic> data,
  KeyStore keys,
) async {
  final envelope = await _openEnvelope(data, keys);
  final callerName = envelope?.callerName;
  final ringId = envelope?.ringId;
  final fallback = actionFor(data) as PushActionIncomingCall;
  return PushActionIncomingCall(
    callId: ringId != null && ringId.isNotEmpty ? ringId : fallback.callId,
    callerName: callerName != null && callerName.isNotEmpty
        ? callerName
        : fallback.callerName,
  );
}

/// What one push should do to this device's notification shade: nothing, the
/// plain content-free alert, or the incoming-call notification.
sealed class PushAction {
  const PushAction();
}

/// Nothing to show: a silent kind, or one this build does not recognise.
class PushActionNone extends PushAction {
  const PushActionNone();
}

/// Show [text] as the plain, content-free notification, on [channel].
class PushActionGenericAlert extends PushAction {
  const PushActionGenericAlert(this.text, this.channel);
  final String text;
  final LocalAlertChannel channel;
}

/// Show, or replace, the incoming-call notification for [callId].
class PushActionIncomingCall extends PushAction {
  const PushActionIncomingCall({
    required this.callId,
    required this.callerName,
  });
  final String callId;
  final String callerName;
}

/// Stop ringing: the caller hung up or the ring timed out.
class PushActionEndCall extends PushAction {
  const PushActionEndCall();
}

/// A channel was read on another device: take down what this device shows for it.
class PushActionClearRead extends PushAction {
  const PushActionClearRead();
}

/// Decides what a push's [data] should do, before anything native is ever
/// touched - so the whole kind-to-action decision, including the branch a
/// `call` kind takes, has a unit test that needs neither a plugin nor an
/// Android device, the same reason [genericAlertTextFor] is its own function.
PushAction actionFor(Map<String, dynamic> data) {
  if (data['kind'] == 'call_end') return const PushActionEndCall();
  if (data['kind'] == 'read') return const PushActionClearRead();
  if (data['kind'] == 'call') {
    return PushActionIncomingCall(
      callId: callIdFor(data),
      callerName: callerNameFor(data),
    );
  }
  final text = genericAlertTextFor(data['kind'] as String?);
  final channel = genericAlertChannelFor(data['kind'] as String?);
  if (text == null || channel == null) return const PushActionNone();
  return PushActionGenericAlert(text, channel);
}

/// The title for [preview]: the sender, with the channel when there is one,
/// since Android has no subtitle line to put it on.
String previewTitle(PushPreviewText preview) => preview.channel == null
    ? preview.title
    : '${preview.title} in #${preview.channel}';

/// The notification id [envelope]'s conversation shows under, or null when it names none.
int? conversationNotificationId(PushEnvelope? envelope) {
  final channelId = envelope?.channelId;
  if (channelId == null || channelId.isEmpty) return null;
  return previewNotificationId(channelId);
}

/// The notification id a `read` push takes down, or null when its envelope will not open, names
/// no channel or is stale, since a replayed old one must not clear a newer notification.
Future<int?> readClearIdFor(
  Map<String, dynamic> data,
  KeyStore keys, {
  required DateTime now,
}) async {
  final envelope = await _openEnvelope(data, keys);
  if (envelope == null || envelope.isStale(now)) return null;
  return conversationNotificationId(envelope);
}

/// One preview to show: its text and the id it shows under.
typedef OpenedPreview = ({PushPreviewText text, int notificationId});

/// The sealed preview in [data]'s `payload`, or null for any reason it cannot
/// be shown, so the caller falls back to the generic line.
Future<OpenedPreview?> openPreview(
  Map<String, dynamic> data,
  KeyStore keys, {
  DateTime? now,
}) async {
  return previewOf(await _openEnvelope(data, keys), now ?? DateTime.now());
}

/// [envelope]'s preview and the id it shows under, or null when it has none.
OpenedPreview? previewOf(PushEnvelope? envelope, DateTime now) {
  final text = envelope?.preview(now);
  if (envelope == null || text == null) return null;
  return (
    text: text,
    notificationId: previewNotificationId(envelope.channelId),
  );
}

Future<PushEnvelope?> _openEnvelope(Map<String, dynamic> data, KeyStore keys) {
  final payload = data['payload'];
  return openPushPayload(payload is String ? payload : null, keys);
}

/// The tap payload that opens the channel a push came from, or null when the
/// envelope names none.
String? tapPayloadFor(PushEnvelope? envelope) {
  final channelId = envelope?.channelId;
  if (channelId == null || channelId.isEmpty) return null;
  return NotificationTarget(channelId: channelId).encode();
}

/// One notification per conversation: two chats stack, one chat shows its
/// latest line. FNV-1a, because String.hashCode is not stable across runs.
int previewNotificationId(String? channelId) {
  if (channelId == null) return previewNotificationIdBase;
  var hash = 0x811c9dc5;
  for (final byte in utf8.encode(channelId)) {
    hash = ((hash ^ byte) * 0x01000193) & 0xffffffff;
  }
  return previewNotificationIdBase + (hash & 0x3fffffff);
}

/// Above the fixed per-channel ids in `LocalAlertChannel`.
const previewNotificationIdBase = 1000;

/// The background isolate entry point FCM invokes when a data message
/// arrives while the app is backgrounded or fully killed - the only two
/// states this ever needs to show anything for. FCM only calls its
/// foreground counterpart, `onMessage`, while the app is genuinely open, and
/// by then the same message is already visible through the live WebSocket
/// the app keeps while foregrounded (see `sync_controller.dart`): stacking a
/// heads-up notification on top of that would tell the user about the exact
/// screen already in front of them, including the (fairly common) case where
/// the server's own foreground signal has gone stale - it is reported only
/// on lifecycle transitions and treated as stale after a minute (see
/// `PushController._reportLifecycle`) - and sent a push despite the device
/// never having left the app. So nothing here listens for `onMessage` at
/// all; this is the whole story.
///
/// Must stay a top-level function with exactly this signature:
/// firebase_messaging spawns a fresh isolate and calls it by reference, so an
/// instance method (which implicitly captures `this`) cannot be registered
/// here, and `@pragma('vm:entry-point')` is what keeps the tree-shaker from
/// removing a function nothing in this isolate visibly calls.
@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) {
  return showPush(
    message.data,
    keys: createPersistentKeyStore(),
    notifications: LocalNotifications(),
    calls: CallNotifications(),
  );
}

/// Posts what [data] asks for through [notifications] and [calls].
Future<void> showPush(
  Map<String, dynamic> data, {
  required KeyStore keys,
  required LocalNotifications notifications,
  required CallNotifications calls,
}) async {
  switch (actionFor(data)) {
    case PushActionNone():
      return;
    case PushActionGenericAlert(:final text, :final channel):
      final envelope = await _openEnvelope(data, keys);
      final preview = previewOf(envelope, DateTime.now());
      await notifications.show(
        preview?.text.body ?? text,
        channel: channel,
        title: preview == null ? null : previewTitle(preview.text),
        id: preview?.notificationId ?? conversationNotificationId(envelope),
        payload: tapPayloadFor(envelope),
        quiet: envelope?.summaryCount != null,
      );
    case PushActionIncomingCall():
      final call = await incomingCallFor(data, keys);
      await calls.showIncomingCall(
        callId: call.callId,
        callerName: call.callerName,
      );
    case PushActionEndCall():
      await calls.endIncomingCalls();
    case PushActionClearRead():
      final id = await readClearIdFor(data, keys, now: DateTime.now());
      if (id != null) await notifications.cancelShown({id});
  }
}
