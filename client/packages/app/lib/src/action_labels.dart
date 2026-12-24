// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one spelling of each action and pane name that more than one surface
/// shows. The rules behind them are in `docs/design/wording.md`.
library;

abstract final class ActionLabels {
  static const createChannel = 'Create channel';
  static const createCategory = 'Create category';
  static const createRole = 'Create role';
  static const createInvite = 'Create invite';
  static const createEmoji = 'Create emoji';
  static const createClip = 'Create clip';
  static const createBot = 'Create bot';
  static const createWebhook = 'Create webhook';
  static const createResetCode = 'Create a reset code';

  /// Reactions are attached, not created; every surface says exactly this.
  static const addReaction = 'Add reaction';

  static const removeMembers = 'Remove members';

  /// Out until they sign in again, which Remove members allows.
  static const removeMayReturn = 'Remove, may come back...';

  /// Out for good, which Ban members allows.
  static const banFromSpace = 'Ban from Space...';

  /// The confirm button of that dialog, without the ellipsis.
  static const confirmBanFromSpace = 'Ban from Space';

  /// Disconnects from a call, nothing lasting; [channelName] where the viewer is not in that call.
  static String ejectFromCall(String? channelName) => channelName == null
      ? 'Eject from call...'
      : 'Eject from call in #${_short(channelName, 12)}...';

  /// Lasts until somebody gives it back, so it never says "remove from" a call's channel.
  static String removeAccess(String channelName) =>
      'Remove access to #${_short(channelName, 16)}...';
  static String noAccess(String channelName) => 'No access to #$channelName';
  static const giveAccessBack = 'Give access back';

  // A menu row cuts its own end, which is where the action's "..." is, so the name gives way first.
  static String _short(String name, int max) => name.runes.length <= max
      ? name
      : '${String.fromCharCodes(name.runes.take(max - 1)).trimRight()}\u2026';

  /// This device's media and cache options, not the Space's limits.
  static const mediaAndCache = 'Media and cache';

  /// The Space's message retention and canvas cap, not this device's options.
  static const retentionAndLimits = 'Retention and limits';

  /// The Space's call defaults: screen-share quality and noise suppression.
  static const spaceVoice = 'Voice and screen share';

  /// The Space settings group for what bounds the Space: calls, retention, storage.
  static const limitsGroup = 'Limits';

  /// The Space settings group for what happened in the Space and how it is running.
  static const insightGroup = 'Insight';
}
