// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Route paths, written by hand rather than generated.
///
/// Every navigation goes through these, so a renamed path is a compile error at
/// the call site instead of a string that silently stops matching.
library;

import '../link_query.dart';

/// The query flag [Routes.channel] sets for `openChat`. Outside [Routes] on
/// purpose: every static string there is a route `route_reachability_test`
/// expects something to navigate to, and a query key is not one.
const _openChatQuery = 'chat';

/// The query flag [Routes.channel] sets for `openDetails`, kept out of
/// [Routes] for the same reason as [_openChatQuery].
const _openDetailsQuery = 'details';

/// The query key [Routes.personalSettingsPane] sets, kept out of [Routes] for
/// the same reason as [_openChatQuery].
const settingsPaneQuery = 'pane';

/// The query key [Routes.personalSettingsPage] sets: a page inside a pane.
const settingsPageQuery = 'page';

/// The query key that asks a settings pane to focus one of its fields.
const settingsFocusQuery = 'focus';

/// The value of [settingsFocusQuery] for the profile pane's About field.
const settingsFocusAbout = 'about';

/// The id of the personal settings pane that lists signed-in devices.
const accountDevicesPane = 'account-devices';

/// The id of the personal settings pane where accounts elsewhere are linked and claimed.
const connectionsPane = 'connections';

/// The id of the personal settings pane for desktop-app behaviour.
const desktopPane = 'desktop';

abstract final class Routes {
  static const onboarding = '/join';

  /// Where an account stays until it is let into the Space.
  static const joinWait = '/waiting';
  static const signIn = '/sign-in';
  static const channels = '/channels';

  /// Where a share from the OS sheet picks its conversation; see `ShareToScreen`.
  static const share = '/share';

  /// Every channel with something new, read through in one place; see `UnreadsScreen`.
  static const unreads = '/unreads';

  /// Every direct message, past the few the rail lists; see `AllMessagesScreen`.
  static const directMessages = '/messages';
  static const personalSettings = '/settings';

  /// [personalSettings] opened on one pane; see [settingsPaneQuery].
  static String personalSettingsPane(String paneId) =>
      '$personalSettings?$settingsPaneQuery=$paneId';
  static const spaceSettings = '/settings/space';

  /// [personalSettingsPane] with one of its pages open; see [settingsPageQuery].
  static String personalSettingsPage(String paneId, String pageId) =>
      '${personalSettingsPane(paneId)}&$settingsPageQuery=$pageId';

  /// The profile pane, with the About field focused.
  static String personalSettingsAbout() =>
      '${personalSettingsPane('profile')}&$settingsFocusQuery=$settingsFocusAbout';

  /// [spaceSettings] opened on one pane; see [settingsPaneQuery].
  static String spaceSettingsPane(String paneId) =>
      '$spaceSettings?$settingsPaneQuery=$paneId';
  static const adminReports = '/settings/reports';
  static const adminJoining = '/settings/joining';
  static const adminInvites = '/settings/invites';
  static const adminRoles = '/settings/roles';

  /// One role's own Permissions/Members/Display tabs, drilled into from
  /// [adminRoles] on a phone width - the compact half of the roles pane's
  /// two-pane layout, a real route rather than a second app bar stacked
  /// inside the first.
  static String adminRole(String roleId) => '$adminRoles/$roleId';
  static const adminRemovedMembers = '/settings/removed-members';
  static const adminLastOnline = '/settings/last-online';
  static const adminOverwrites = '/settings/permissions';
  static const channelSettings = '/settings/channel';
  static const adminEmoji = '/settings/emoji';
  static const adminSoundboard = '/settings/soundboard';
  static const adminAnalytics = '/settings/analytics';
  static const adminPerformance = '/settings/performance';
  static const adminSpaceVoice = '/settings/space-voice';
  static const adminStorage = '/settings/storage';
  static const adminExport = '/settings/export';
  static const adminMoveServer = '/settings/move-server';
  static const adminAuditLog = '/settings/audit-log';
  static const auditTargetQuery = 'target';

  /// [adminAuditLog] opened on the changes to one channel or other target.
  static String adminAuditLogFor(String targetId) =>
      '$adminAuditLog?$auditTargetQuery=$targetId';
  static const adminDebugLogs = '/settings/debug-logs';
  static const adminServerMetrics = '/settings/server-metrics';
  static const adminDock = '/settings/dock';
  static const adminBots = '/settings/bots';
  static const adminWebhooks = '/settings/webhooks';
  static const adminAccountRecovery = '/settings/account-recovery';
  static const debugLog = '/settings/debug-log';
  static const callStats = '/settings/call-stats';

  /// One module's manifest and lifecycle, drilled into from the Dock.
  ///
  /// [source] is the community source it was listed under, so the screen
  /// reads its manifest from there; null is the official one.
  static String adminDockModule(String moduleId, {String? source}) =>
      _withSource('$adminDock/$moduleId', source);

  static String _withSource(String path, String? source) => source == null
      ? path
      : '$path?source=${Uri.encodeQueryComponent(source)}';

  /// The messages of one channel. [openChat] arrives to read them: a voice
  /// channel then opens its chat and leaves its call unjoined (see
  /// `VoiceScreen.openChat`); a text channel ignores it. [openDetails]
  /// arrives to look over a voice channel's calls without joining (see
  /// `VoiceScreen.openDetails`).
  static String channel(
    String id, {
    bool openChat = false,
    bool openDetails = false,
  }) => switch ((openChat, openDetails)) {
    (true, _) => '${_channelPath(id)}?$_openChatQuery=1',
    (_, true) => '${_channelPath(id)}?$_openDetailsQuery=1',
    _ => _channelPath(id),
  };

  static String _channelPath(String id) =>
      '/channels/${Uri.encodeComponent(id)}';

  /// One message in [channelId]: opens the channel scrolled to it and lit.
  /// Always reads rather than joins, like a jump from search (see `openChat`).
  static String message(String channelId, String messageId) =>
      '${_channelPath(channelId)}/m/${Uri.encodeComponent(messageId)}';

  /// Whether [uri] was built by [channel] with `openChat`.
  static bool opensChat(Uri uri) => queryParam(uri, _openChatQuery) == '1';

  /// Whether [uri] was built by [channel] with `openDetails`.
  static bool opensDetails(Uri uri) =>
      queryParam(uri, _openDetailsQuery) == '1';

  /// The channel [uri] reads the chat of, from a `openChat` channel route or a message link; null for any other.
  static String? chatArrivalChannel(Uri uri) {
    final parts = uri.pathSegments;
    if (parts.length < 2 || parts.first != 'channels') return null;
    final isMessage = parts.length == 4 && parts[2] == 'm';
    if (!isMessage && !(parts.length == 2 && opensChat(uri))) return null;
    return parts[1];
  }

  /// The pattern go_router matches, as distinct from a built path.
  static const channelPattern = '/channels/:channelId';

  /// [message]'s pattern, relative to `/channels`. A sibling of the channel's
  /// own route rather than nested under it, or both would stack as pages.
  static const messagePattern = ':channelId/m/:messageId';

  /// A thread's own messages, opened from a message's context menu rather
  /// than from the rail - see docs/decisions/0005-threads.md.
  static String thread(String id) => '/thread/${Uri.encodeComponent(id)}';

  static const threadPattern = '/thread/:channelId';

  /// A Dock panel on its own page, where no third pane fits (decision 0132).
  static String modulePanel(String moduleId, String command) =>
      '/panel/$moduleId/$command';

  static const modulePanelPattern = '/panel/:moduleId/:command';

  /// A module's web app on a page of its own (decision 0149).
  static String webApp(String channelId, String moduleId) =>
      '/play/$channelId/$moduleId';

  static const webAppPattern = '/play/:channelId/:moduleId';
}

/// The channel id in [path], or null when [path] is not a channel route.
///
/// Only the first segment: `/channels/<channel>/m/<message>` is that channel.
String? channelIdInPath(String path) {
  const prefix = '${Routes.channels}/';
  if (!path.startsWith(prefix)) return null;
  final id = path.substring(prefix.length).split('/').first;
  return id.isEmpty ? null : id;
}
