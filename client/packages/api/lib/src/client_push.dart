// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';
import 'exceptions.dart';
import 'models.dart';
import 'client.dart';
import 'client_transport.dart';

/// Push registration, lifecycle reporting, and the caller's own account-wide
/// notification preference: the `push` tag.
///
/// Split out of `client.dart` purely to stay under this repo's line budget;
/// it used to sit directly on [SlimmApi] as a "--- Push ---" section.
extension SlimmApiPush on SlimmApi {
  /// Registers, or replaces, this device's push registration. The server seals
  /// a content-free envelope to [pushPublicKey]; only this device holds the
  /// matching private key, so a device that never registers one gets no push.
  ///
  /// [includeContent] is the member's explicit choice about a sealed preview,
  /// saved to the account. Null (the default) leaves the account's own choice
  /// alone, so a device that never toggled cannot reset one made elsewhere.
  Future<void> registerPush({
    required String platform,
    required String pushToken,
    String? voipPushToken,
    required String pushPublicKey,
    bool? includeContent,
  }) =>
      send(
        'PUT',
        '/push',
        body: {
          'platform': platform,
          'push_token': pushToken,
          'voip_push_token': voipPushToken,
          'push_public_key': pushPublicKey,
          if (includeContent != null) ...{
            'include_content': includeContent,
            'include_content_chosen': true,
          },
        },
        expectNoContent: true,
      );

  /// Whether push envelopes carry a message preview: the account's choice,
  /// else the server default.
  Future<bool> pushPreview() async {
    final json = await send('GET', '/push/preview');
    return (json as Map<String, dynamic>)['include_content'] as bool;
  }

  /// Saves the member's explicit preview choice to the account.
  Future<void> setPushPreview(bool includeContent) =>
      send('PUT', '/push/preview', body: {'include_content': includeContent});

  /// The account's hold-music choice, or null if it was never made.
  Future<bool?> holdMusic() async {
    final json = await send('GET', '/me/hold-music');
    return (json as Map<String, dynamic>)['enabled'] as bool?;
  }

  Future<void> setHoldMusic(bool enabled) =>
      send('PUT', '/me/hold-music', body: {'enabled': enabled});

  /// Clears this device's push registration.
  Future<void> unregisterPush() =>
      send('DELETE', '/push', expectNoContent: true);

  /// Reports this device's app lifecycle state. Push is triggered from this
  /// self-reported state rather than WebSocket presence, because a suspended
  /// but still-connected socket is not proof the app can show a notification.
  Future<void> reportPushLifecycle({required String state}) => send(
        'PUT',
        '/push/lifecycle',
        body: {'state': state},
        expectNoContent: true,
      );

  /// Reads the caller's own notification preference. Account-wide, unlike
  /// every other call in this extension: which messages are worth waking any
  /// of this account's devices for, not one device's own registration.
  ///
  /// A [NotFoundException] means this server predates the route, which a
  /// caller must read as "not offered here", never as
  /// [NotificationPreference.everything].
  Future<NotificationPreference> notificationPreference() async {
    final json = await send('GET', '/push/preference');
    return NotificationPreference.parse(
      (json as Map<String, dynamic>)['preference'] as String,
    );
  }

  /// Sets the caller's own notification preference. Enforced where push
  /// recipients are computed, before a device is ever woken - never a filter
  /// this client applies to a push that has already landed.
  Future<NotificationPreference> setNotificationPreference(
    NotificationPreference preference,
  ) async {
    final json = await send(
      'PUT',
      '/push/preference',
      body: {'preference': preference.wire},
    );
    return NotificationPreference.parse(
      (json as Map<String, dynamic>)['preference'] as String,
    );
  }

  /// The caller's own per-channel overrides - only channels actually
  /// overridden; having no entry means following the default.
  Future<List<ChannelNotificationOverride>>
      listChannelNotificationOverrides() async {
    final json = await send('GET', '/notification-preferences/channels');
    return (json as List<dynamic>)
        .map(
          (e) => ChannelNotificationOverride.fromJson(
            e as Map<String, dynamic>,
          ),
        )
        .toList(growable: false);
  }

  /// Sets [channelId]'s own override. [NotificationPreference.everything] is
  /// stored too, since a read-only channel or a bot's post defaults to
  /// mentions; follow the default again with [clearChannelNotificationOverride].
  Future<ChannelNotificationOverride> setChannelNotificationOverride(
    String channelId,
    NotificationPreference preference,
  ) async {
    final json = await send(
      'PUT',
      '/notification-preferences/channels/$channelId',
      body: {'preference': preference.wire},
    );
    return ChannelNotificationOverride.fromJson(json as Map<String, dynamic>);
  }

  /// The voice channels this account asked to hear about; a channel left off has no entry.
  Future<List<VoiceNotification>> listVoiceNotifications() async {
    final json = await send('GET', '/voice-notifications/channels');
    return (json as List<dynamic>)
        .map((e) => VoiceNotification.fromJson(e as Map<String, dynamic>))
        .toList(growable: false);
  }

  /// Changes this account's choice for one voice channel; a field left null stays as it is, and
  /// off with no streaming clears it. A server from before that refuses a lone field.
  Future<VoiceNotification> setVoiceNotification(
    String channelId, {
    VoiceJoinMode? joins,
    bool? streams,
  }) async {
    final json = await send(
      'PUT',
      '/voice-notifications/channels/$channelId',
      body: {
        if (joins != null) 'joins': joins.wire,
        if (streams != null) 'streams': streams,
      },
    );
    return VoiceNotification.fromJson(json as Map<String, dynamic>);
  }

  /// Clears [channelId]'s override, reverting it to the account default.
  Future<void> clearChannelNotificationOverride(String channelId) => send(
        'DELETE',
        '/notification-preferences/channels/$channelId',
        expectNoContent: true,
      );

  /// The ids of the categories this account muted.
  Future<List<String>> listCategoryMutes() async {
    final json = await send('GET', '/notification-preferences/categories');
    return [
      for (final entry in json as List<dynamic>)
        (entry as Map<String, dynamic>)['category_id'] as String,
    ];
  }

  /// Mutes every channel in [categoryId] and its sub-categories that has no override of its own.
  Future<void> muteCategory(String categoryId) =>
      send('PUT', '/notification-preferences/categories/$categoryId');

  /// Unmutes [categoryId].
  Future<void> unmuteCategory(String categoryId) => send(
        'DELETE',
        '/notification-preferences/categories/$categoryId',
        expectNoContent: true,
      );
}
