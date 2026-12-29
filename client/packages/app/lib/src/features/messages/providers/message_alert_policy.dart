// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether a live message should alert on this device, shared by the chime and the desktop banner so they cannot drift; [MessageAlertPolicy.callRings] is the same answer for a call.
/// Follows the server's push gate in order: own, blocked or deleted senders never alert; a lobby never does; a private thread alerts only those in it or mentioned; then the channel override, else the parent's for a thread, else a category mute, else the stricter of the channel's own default and the account's; the notification schedule has the last word.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart' show Channel, hasMessageFromIn;

import '../../../permissions.dart';
import '../../members/providers/blocks_controller.dart';
import '../../members/providers/presence_controller.dart';
import '../../members/providers/user_profiles.dart';
import '../../channels/providers/channel_notification_overrides_controller.dart';
import '../../settings/providers/notification_preference_controller.dart';
import '../../settings/providers/notification_schedule_controller.dart';
import '../../settings/providers/notification_schedule_rules.dart';
import '../../settings/providers/notification_sound_rules.dart';
import '../../../providers/providers.dart';
import '../../../providers/sync_controller.dart';

/// What an alert needs to know about a message it was allowed to raise.
class MessageAlert {
  const MessageAlert({
    required this.isDm,
    required this.mentionsSelf,
    this.isThread = false,
  });

  final bool isDm;
  final bool mentionsSelf;

  /// Written in a thread, which no rail row lights for.
  final bool isThread;
}

/// How old the schedule and the account preference may be before an alert
/// refetches them. A snooze or a changed preference set on another device while
/// this one stays connected arrives as nothing at all, so this bounds how long
/// the desktop keeps chiming through it. A `var` so a test can shrink it.
@visibleForTesting
var alertStateMaxAge = const Duration(minutes: 1);

/// How long a message waits for a channel this device has not stored yet.
@visibleForTesting
var alertNewChannelWait = const Duration(seconds: 2);

/// How long an alert waits for that refetch before it uses what it already has.
/// A `var` so a test can shrink it.
@visibleForTesting
var alertRefreshWait = const Duration(seconds: 2);

/// [SyncController.framesApplied], as a seam an alert can wait on.
final syncFramesAppliedProvider = Provider<Future<void> Function()>(
  (ref) =>
      () => ref.read(syncControllerProvider.notifier).framesApplied(),
);

final messageAlertPolicyProvider = Provider<MessageAlertPolicy>(
  MessageAlertPolicy.new,
);

class MessageAlertPolicy {
  MessageAlertPolicy(this._ref);

  final Ref _ref;

  /// Whether this account can post in each channel, for [_canSendIn].
  final Map<String, ({bool value, DateTime at})> _canSend = {};

  /// A thread's parent channel never changes, so each is asked for once.
  final Map<String, api.ThreadParent?> _parents = {};

  /// When each provider was last known good, for [alertStateMaxAge].
  final Map<Object, DateTime> _loadedAt = {};

  /// The first message of a new DM arrives before sync stores its channel,
  /// and without the row it would be judged as a channel. Sync applying that
  /// frame is what stores it, or finds it never will be, as for a thread.
  Future<Channel?> _channelRow(String channelId) async {
    final store = await _ref.read(storeProvider.future);
    final row = await store.channelRow(channelId);
    if (row != null) return row;
    try {
      await _ref.read(syncFramesAppliedProvider)().timeout(alertNewChannelWait);
    } on TimeoutException {
      return null;
    }
    return store.channelRow(channelId);
  }

  /// The alert [message] earns, or null when it should stay quiet.
  Future<MessageAlert?> evaluate(api.Message message) async {
    final selfId = _ref.read(sessionProvider).tokens?.userId;
    if (!messageEarnsASound(
      authorId: message.authorId,
      selfId: selfId,
      authorBlocked: _ref.read(blocksProvider).hides(message),
    )) {
      return null;
    }

    // Do not disturb silences chat too (decision 0136); the server withholds the push the same way.
    if (_ref.read(ownVisibilityProvider) == api.PresenceVisibility.dnd) {
      return null;
    }

    final channel = await _channelRow(message.channelId);
    // A lobby's chat is never on screen, so the server pushes nothing for it either.
    if (channel?.createsRooms == true) return null;
    final isDm = channel?.kind == 'dm';
    // A silent message addresses nobody, not even in a DM.
    final addressesMe = isDm && !message.silent;
    final privateUnder = channel?.privateUnder;
    // The server marks what is said in a private thread as mentioning those in it, unless it was silent; others only look in.
    final looksOn = privateUnder != null && !message.mentionsMe;
    if (looksOn && !message.silent) return null;
    final parentId =
        privateUnder ?? await _parentChannelId(channel, message.channelId);
    // The server resolves this per viewer, including role and broadcast rights the client cannot see.
    final mentionsSelf =
        !isDm &&
        (message.mentionsMe ||
            !message.silent &&
                await _inOwnThread(parentId, message.channelId, selfId));

    final overrides = _ref.read(channelNotificationOverridesProvider);
    final preference =
        overrides.overrideFor(message.channelId) ??
        (parentId == null ? null : overrides.overrideFor(parentId)) ??
        (overrides.isCategoryMuted(await _categoryOf(channel, parentId))
            ? api.NotificationPreference.nothing
            : null) ??
        stricterPreference(
          await _channelDefault(channel, parentId),
          await _accountDefaultIn(message, isDm: addressesMe),
        );
    if (!channelEarnsASound(
      channelOverride: preference,
      isDm: addressesMe,
      mentionsSelf: mentionsSelf,
    )) {
      return null;
    }

    final schedule = await _current(
      notificationScheduleProvider,
      notificationScheduleProvider.future,
    );
    if (!scheduleEarnsASound(
      state: evaluateNotificationSchedule(schedule),
      channelAllowed:
          schedule?.allowedChannelIds.any(
            (id) => id == message.channelId || id == parentId,
          ) ??
          false,
      authorAllowed:
          schedule?.allowedUserIds.contains(message.authorId) ?? false,
      isDm: addressesMe,
      mentionsSelf: mentionsSelf,
    )) {
      return null;
    }
    // Last, as it asks the server: only somebody who chose every message gets this far.
    if (looksOn && !await _isInThread(message.channelId, selfId)) return null;
    return MessageAlert(
      isDm: isDm,
      mentionsSelf: mentionsSelf,
      isThread: parentId != null && privateUnder == null,
    );
  }

  /// Whether a call in [channelId] may ring here: not when this account chose "Nothing" for the conversation, or for everything.
  /// The notification schedule does not narrow a call (decision 0033), and Do not disturb rings are never sent.
  Future<bool> callRings(String channelId) async {
    final preference =
        _ref
            .read(channelNotificationOverridesProvider)
            .overrideFor(channelId) ??
        await _accountPreference();
    return preference != api.NotificationPreference.nothing;
  }

  /// A channel's own default, or its parent's for a thread: a thread has none
  /// of its own.
  Future<api.NotificationPreference?> _channelDefault(
    Channel? channel,
    String? parentId,
  ) async {
    if (parentId == null) {
      return channel == null ? null : channelDefaultOf(channel);
    }
    final store = await _ref.read(storeProvider.future);
    final parent = await store.channelRow(parentId);
    return parent == null ? null : channelDefaultOf(parent);
  }

  /// The category a channel is filed under, its parent's for a thread.
  Future<String?> _categoryOf(Channel? channel, String? parentId) async {
    if (parentId == null) return channel?.categoryId;
    final store = await _ref.read(storeProvider.future);
    return (await store.channelRow(parentId))?.categoryId;
  }

  /// What [channelId] hangs off when it is a thread, from the same cache [evaluate] fills.
  Future<api.ThreadParent?> threadParentOf(String channelId) async {
    await _parentChannelId(null, channelId);
    return _parents[channelId];
  }

  /// A thread's parent channel, null for any other channel or when the parent
  /// cannot be found (the thread then follows the account). A thread is never
  /// listed, so this device usually holds no row for it; the server then says
  /// whether the id is one.
  Future<String?> _parentChannelId(Channel? channel, String channelId) async {
    if (channel != null && channel.parentMessageId == null) return null;
    if (!_parents.containsKey(channelId)) {
      try {
        _parents[channelId] = await _ref
            .read(apiProvider)
            .getThreadParent(channelId);
      } on api.ApiException catch (error, stack) {
        api.reportFailure(
          api.LogTag.ui,
          'look up the parent channel of a thread for alerts',
          error,
          stack,
        );
        return null;
      }
    }
    return _parents[channelId]?.parentChannelId;
  }

  /// Whether this account started the thread or already replied in it, which
  /// counts as a mention like Discord. Backs up the server's own `mentionsMe`
  /// for a server that predates the rule; a silent message mentions nobody.
  Future<bool> _inOwnThread(
    String? parentId,
    String channelId,
    String? selfId,
  ) async {
    if (parentId == null || selfId == null) return false;
    if (_parents[channelId]?.parentAuthorId == selfId) return true;
    final store = await _ref.read(storeProvider.future);
    return hasMessageFromIn(store, channelId, selfId);
  }

  /// Whether this account is in the private thread [channelId]. False when that
  /// cannot be read: a silent message is the one to miss, not to be told of
  /// without being in it.
  Future<bool> _isInThread(String channelId, String? selfId) async {
    try {
      final people = await _ref
          .read(apiProvider)
          .listThreadMembers(channelId)
          .timeout(alertRefreshWait);
      return people.any((one) => one.userId == selfId);
    } on Object catch (error, stack) {
      api.reportFailure(
        api.LogTag.ui,
        'check whether you are in a private thread',
        error,
        stack,
      );
      return false;
    }
  }

  /// The account default as it applies to [message]: "everything" reads as
  /// "mentions" where this account cannot post or when a bot or webhook wrote
  /// it (see [readOnlyDefault]).
  Future<api.NotificationPreference?> _accountDefaultIn(
    api.Message message, {
    required bool isDm,
  }) async {
    final account = await _accountPreference();
    if (isDm || !readOnlyDefaultApplies(account)) return account;
    return readOnlyDefault(
      account,
      canSend: await _canSendIn(message.channelId),
      automated: await _isAutomated(message),
    );
  }

  /// Whether a bot or webhook wrote [message]. A profile that cannot be
  /// resolved reads as a person, so a failed lookup never silences anything.
  Future<bool> _isAutomated(api.Message message) async {
    if (message.webhookUsername != null) return true;
    final authorId = message.authorId;
    if (authorId == null) return false;
    try {
      final profile = await _ref
          .read(batchProfilesControllerProvider.notifier)
          .profile(authorId)
          .timeout(alertRefreshWait);
      return profile != null && (profile.isBot || profile.isWebhook);
    } on Object catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.ui,
        'Could not tell whether a bot wrote a message; treating it as a person',
        error,
        stack,
      );
      return false;
    }
  }

  /// Whether this account can post in [channelId], cached for
  /// [alertStateMaxAge]. True when it cannot be read, so a failed lookup
  /// never silences anything.
  Future<bool> _canSendIn(String channelId) async {
    final cached = _canSend[channelId];
    if (cached != null &&
        DateTime.now().difference(cached.at) <= alertStateMaxAge) {
      return cached.value;
    }
    try {
      final perms = await _ref
          .read(apiProvider)
          .getChannelPermissions(channelId)
          .timeout(alertRefreshWait);
      final value = perms.hasPermission(Perm.sendMessages);
      _canSend[channelId] = (value: value, at: DateTime.now());
      return value;
    } on Object catch (error, stack) {
      api.reportFailure(
        api.LogTag.ui,
        'check whether you can send in a channel',
        error,
        stack,
      );
      return cached?.value ?? true;
    }
  }

  /// The account's own "Notify me for", null when it cannot be read, so a
  /// failure of any kind (including a body the client could not parse) never
  /// silences a message the person did not ask to silence.
  Future<api.NotificationPreference?> _accountPreference() => _current(
    notificationPreferenceProvider,
    notificationPreferenceProvider.future,
  );

  /// [provider]'s value, refetched first when it failed or is older than
  /// [alertStateMaxAge]. Falls back to whatever it holds if the refetch is
  /// slow or fails, so a bad network never silences or floods an alert.
  Future<T?> _current<T>(
    ProviderBase<AsyncValue<T>> provider,
    Refreshable<Future<T>> future,
  ) async {
    final now = DateTime.now();
    final loadedAt = _loadedAt[provider] ?? now;
    final failed = _ref.exists(provider) && _ref.read(provider).hasError;
    if (failed || now.difference(loadedAt) > alertStateMaxAge) {
      _ref.invalidate(provider);
      _loadedAt[provider] = now;
    } else {
      _loadedAt[provider] = loadedAt;
    }
    try {
      return await _ref.read(future).timeout(alertRefreshWait);
    } on Object catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.ui,
        'Could not read the notification setting in time; using the default',
        error,
        stack,
      );
      return _ref.exists(provider) ? _ref.read(provider).valueOrNull : null;
    }
  }
}
