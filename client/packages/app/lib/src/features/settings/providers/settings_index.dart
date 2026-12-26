// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What settings search can find: every settings row by pane, label and the
/// words someone might type for it. Panes build their rows lazily, so the
/// labels cannot be read at runtime; `settings_search_index_test.dart` fails
/// when a rendered row is missing here, so the two cannot drift apart.
library;

import 'package:slimm_platform/platform.dart';

import '../../../routing/routes.dart' show connectionsPane, desktopPane;
import 'settings_index_appearance.dart';
import 'settings_index_call_stats.dart';
import 'settings_index_gates.dart';
import 'settings_index_voice.dart';

export 'settings_index_appearance.dart';
export 'settings_index_call_stats.dart';
export 'settings_index_gates.dart' show SettingsGate;
export 'settings_index_space.dart';
export 'settings_index_voice.dart';

const _devicesPage = 'account-devices';

/// The pane holding the data export and account deletion.
const aboutPane = 'about';

/// One searchable setting.
class SettingsEntry {
  const SettingsEntry(
    this.pane,
    this.label, {
    this.description,
    this.keywords = const [],
    this.conditional = false,
    this.available,
    this.gate,
    this.gatedKeywords = const [],
    this.keywordGate,
  });

  /// App state the entry needs to exist, resolved by `settingsGatedEntries`.
  final SettingsGate? gate;

  /// Keywords that only count while [keywordGate] is open.
  final List<String> gatedKeywords;
  final SettingsGate? keywordGate;

  /// Where the row exists at all; null means everywhere.
  final bool Function()? available;

  /// The pane id it lives on, as `?pane=` names it.
  final String pane;

  /// The row's own label, which is also how the pane finds it to highlight.
  final String label;
  final String? description;

  /// Other words for it: what someone types who does not know the label.
  final List<String> keywords;

  /// This entry with [more] added to its keywords.
  SettingsEntry withKeywords(List<String> more) => SettingsEntry(
    pane,
    label,
    description: description,
    keywords: [...keywords, ...more],
    conditional: conditional,
    available: available,
  );

  /// Shown only on some platforms or in some states, so a render may lack it.
  final bool conditional;
}

const personalSettingsIndex = <SettingsEntry>[
  SettingsEntry(
    'profile',
    'How others see you',
    description: 'Updates as you edit below.',
    keywords: ['preview', 'profile card'],
  ),
  SettingsEntry(
    'profile',
    'Identity',
    keywords: ['avatar', 'picture', 'photo', 'display name', 'username'],
  ),
  SettingsEntry(
    'profile',
    'About you',
    keywords: ['bio', 'pronouns', 'profile colour', 'color'],
  ),
  SettingsEntry(
    'profile',
    'Activity',
    description:
        'Shown to people who see your status, never when appearing offline.',
    keywords: ['status', 'rich presence'],
  ),
  SettingsEntry(
    'profile',
    "Show what I'm listening to",
    description: 'Shows the track from a media player on this device.',
    keywords: ['music', 'now playing', 'song', 'media player'],
  ),
  SettingsEntry(
    connectionsPane,
    'Linked accounts',
    description: 'Shown on your profile.',
    keywords: ['connections', 'discord', 'steam', 'link'],
    gatedKeywords: ['spotify'],
    keywordGate: SettingsGate.spotifyConfigured,
    conditional: true,
  ),
  SettingsEntry(
    connectionsPane,
    'Discord',
    keywords: ['connections', 'link', 'unlink'],
    conditional: true,
  ),
  SettingsEntry(
    connectionsPane,
    'Slack',
    keywords: ['connections', 'link', 'unlink'],
    gate: SettingsGate.slackLink,
    conditional: true,
  ),
  SettingsEntry(
    connectionsPane,
    'Steam',
    keywords: ['connections', 'link', 'unlink', 'game'],
    conditional: true,
  ),
  SettingsEntry(
    'profile',
    "Share what I'm playing",
    description: 'Shows your Steam game to people who see your status.',
    keywords: ['game', 'steam', 'playing', 'activity', 'status'],
    gate: SettingsGate.steamLinked,
    conditional: true,
  ),
  SettingsEntry(
    connectionsPane,
    'Link code',
    description: 'Paste the code from the browser page.',
    keywords: ['discord', 'connections', 'link', 'finish', 'paste'],
    conditional: true,
  ),
  SettingsEntry(
    connectionsPane,
    'This was me',
    description: 'Say who you were before this Space was copied.',
    keywords: ['discord', 'slack', 'connections', 'claim', 'old account'],
    conditional: true,
  ),
  SettingsEntry(
    connectionsPane,
    'I have a code',
    description: 'A claim code from an administrator of this Space.',
    keywords: ['discord', 'slack', 'connections', 'claim code', 'imported'],
    conditional: true,
  ),
  SettingsEntry(
    connectionsPane,
    'Claim an old account',
    description: 'If this Space was copied from Discord or Slack.',
    keywords: [
      'discord',
      'slack',
      'connections',
      'claim',
      'history',
      'imported',
    ],
    conditional: true,
  ),
  SettingsEntry(
    connectionsPane,
    'Spotify',
    keywords: ['connections', 'link', 'unlink', 'music'],
    gate: SettingsGate.spotifyConfigured,
    conditional: true,
  ),
  SettingsEntry(
    'profile',
    'Show my Spotify track',
    description: 'Shows your track even when you play on another device.',
    keywords: ['listening', 'music', 'now playing', 'song', 'spotify'],
    gate: SettingsGate.spotifyLinked,
    conditional: true,
  ),
  SettingsEntry(
    _devicesPage,
    'Devices',
    description: 'Everywhere this account is signed in.',
    keywords: ['sessions', 'sign out', 'logout', 'version'],
  ),
  SettingsEntry(
    aboutPane,
    'Your data',
    description: 'A copy of what you wrote and uploaded.',
    conditional: true,
    keywords: [
      'export',
      'download my data',
      'archive',
      'backup',
      'portability',
    ],
  ),
  SettingsEntry(
    aboutPane,
    'Download my data',
    description: 'Messages, reactions, saved items, notes and uploads.',
    keywords: ['export', 'archive', 'backup', 'portability'],
  ),
  SettingsEntry(
    _devicesPage,
    'Delete account',
    description: 'Permanently removes you and signs out every device.',
    keywords: ['remove account', 'close account', 'erase'],
    conditional: true,
  ),
  SettingsEntry(
    _devicesPage,
    'App lock',
    description: 'Locks slim-m on this device.',
    keywords: ['face id', 'fingerprint', 'biometric', 'passcode'],
    conditional: true,
  ),
  SettingsEntry(
    _devicesPage,
    'Sign-in',
    description: "How you prove it's you on a new device.",
    keywords: ['2fa', 'two factor', 'totp', 'authenticator', 'security'],
  ),
  SettingsEntry(
    _devicesPage,
    'Password',
    description: 'Changing it signs out your other devices.',
    keywords: ['change password', 'security'],
  ),
  ...appearanceSettingsIndex,
  SettingsEntry(
    'notifications',
    'Show message text',
    keywords: ['preview', 'privacy', 'push'],
  ),
  SettingsEntry(
    'notifications',
    'Message text on lock screen',
    keywords: ['preview', 'privacy', 'push'],
    conditional: true,
    available: _mobile,
  ),
  SettingsEntry(
    'notifications',
    'Notification schedule',
    description: 'Only notify during the hours you set.',
    keywords: ['quiet hours', 'do not disturb', 'snooze'],
  ),
  SettingsEntry(
    'notifications',
    'Message, mention and error sounds',
    keywords: ['sound', 'chime', 'audio', 'mute'],
  ),
  SettingsEntry(
    'notifications',
    'Interface sounds',
    description: 'Soft cues for sending, joining and muting.',
    keywords: ['sound', 'send sound', 'mute sound', 'ringback', 'chime'],
  ),
  SettingsEntry(
    'notifications',
    'Haptics',
    description: 'Vibrate for taps, holds and alerts.',
    keywords: ['vibration', 'vibrate', 'haptic feedback'],
    conditional: true,
    available: _mobile,
  ),
  SettingsEntry(
    'notifications',
    'Dock module sounds',
    description: 'Lets modules play short sounds.',
  ),
  SettingsEntry(
    'notifications',
    'Notify me for',
    keywords: ['mentions', 'all messages', 'push'],
  ),
  SettingsEntry('notifications', 'When to notify'),
  SettingsEntry(
    'notifications',
    'Sounds',
    keywords: ['audio', 'haptics', 'vibration'],
  ),
  ...voiceSettingsIndex,
  ...callStatsSettingsIndex,
  SettingsEntry(
    'performance',
    'Load images in chat',
    description: 'Fetches images in messages as you scroll, using your data.',
    keywords: ['data', 'images', 'download', 'auto-download', 'media'],
  ),
  SettingsEntry(
    'performance',
    'Autoplay GIFs',
    description: 'Whether gifs move on their own.',
    keywords: ['gif', 'animation', 'animated'],
  ),
  SettingsEntry(
    'performance',
    'Link previews',
    description: 'Whether links get a preview card.',
    keywords: ['embed', 'unfurl', 'card'],
  ),
  SettingsEntry(
    'performance',
    'Attachment preview quality',
    description: 'How sharply attachments are drawn in messages.',
    keywords: ['images', 'resolution'],
  ),
  SettingsEntry(
    'performance',
    'Image cache',
    description: 'How much memory recent images may use.',
    keywords: ['memory', 'ram'],
  ),
  SettingsEntry(
    'performance',
    'Media',
    description: 'What loads and plays on its own.',
  ),
  SettingsEntry(
    'performance',
    'Storage',
    description: 'How much this device keeps around.',
    keywords: ['cache', 'disk', 'clear'],
  ),
  SettingsEntry(
    desktopPane,
    'Startup',
    description: 'What happens when the app opens.',
    keywords: ['boot', 'launch', 'login'],
    available: _desktop,
  ),
  SettingsEntry(
    desktopPane,
    'Start on login',
    description: 'Opens slim-m in the tray when you sign in.',
    keywords: ['autostart', 'startup', 'boot', 'tray'],
    conditional: true,
    available: _desktop,
  ),
  SettingsEntry(
    desktopPane,
    'Window',
    description: 'What the close button does.',
    keywords: ['close', 'quit', 'tray'],
    available: _desktop,
  ),
  SettingsEntry(
    desktopPane,
    'Close to tray',
    description: 'Closing the window keeps slim-m running in the tray.',
    keywords: ['quit', 'exit', 'close button', 'minimize', 'tray'],
    available: _desktop,
  ),
  SettingsEntry(
    desktopPane,
    'Startup splash',
    description: 'How long the splash shows when the app opens.',
    keywords: ['startup', 'launch', 'loading'],
    available: _desktop,
  ),
  SettingsEntry(
    'performance',
    'History',
    description: 'How many messages load when you scroll back.',
  ),
  SettingsEntry(
    'performance',
    'Message page size',
    keywords: ['history', 'scrollback'],
  ),
  SettingsEntry(
    'blocked',
    'People you blocked',
    description: 'You stop seeing and hearing from them; they are not told.',
    keywords: ['block', 'unblock'],
  ),
  SettingsEntry(
    'report-status',
    'Reports you filed',
    description: 'Reports from this device, and whether each is still open.',
    keywords: ['report'],
  ),
  SettingsEntry(
    'report-status',
    'Check a report by ID',
    description: 'Paste the ID of a report from another device.',
  ),
  SettingsEntry(
    'troubleshooting',
    'This device',
    keywords: ['debug log', 'logs', 'diagnostics', 'bug'],
  ),
  SettingsEntry(
    'troubleshooting',
    'Call stats',
    description: 'Live audio and video numbers for a call.',
    keywords: ['bitrate', 'fps', 'packet loss', 'latency', 'network'],
  ),
  SettingsEntry(
    'troubleshooting',
    'Debug log',
    description: 'What this device caught this session.',
    keywords: ['logs', 'diagnostics', 'errors', 'bug'],
  ),
  SettingsEntry(
    'troubleshooting',
    'Send debug log',
    description: 'Share it with the admins.',
    keywords: ['report', 'bug', 'logs', 'send'],
  ),
  SettingsEntry(
    'troubleshooting',
    'Copy call diagnostics',
    description: 'Audio and video numbers to paste into a bug report.',
    keywords: ['report', 'bug', 'logs', 'call', 'quality', 'copy'],
  ),
  SettingsEntry(
    'troubleshooting',
    'Device check',
    description: 'Tests your microphone, camera and screen capture.',
    keywords: ['microphone', 'camera', 'screen capture', 'permissions'],
  ),
  SettingsEntry(
    'troubleshooting',
    'Connection',
    description: 'How this device reaches the server right now.',
    keywords: ['route', 'cloudflare', 'lan', 'ping', 'relay', 'location'],
  ),
  SettingsEntry(
    'troubleshooting',
    'Connection test',
    description: 'Latency and speed to the server.',
    keywords: ['speed', 'ping', 'latency', 'lan', 'cloudflare', 'network'],
  ),
  SettingsEntry(
    'troubleshooting',
    'Last call audio',
    description: 'How the audio held up.',
    keywords: ['voice', 'static', 'jitter', 'packet loss', 'quality', 'call'],
  ),
  SettingsEntry(
    'troubleshooting',
    'Notifications',
    description: 'Reset push on this phone.',
    keywords: ['push', 'alert', 'reset'],
    conditional: true,
  ),
  SettingsEntry(
    'notifications',
    'Test notification',
    keywords: ['notifications', 'push', 'alert', 'send test'],
    conditional: true,
  ),
  SettingsEntry(
    'troubleshooting',
    'Reset notifications',
    description: 'Try this if notifications stopped arriving on this phone.',
    keywords: ['notifications', 'push', 'register', 'ios', 'iphone'],
    conditional: true,
  ),
  SettingsEntry(
    'troubleshooting',
    'Record a mic sample',
    description: 'Save 30 seconds of your raw microphone to a file.',
    keywords: ['microphone', 'recording', 'wav', 'noise', 'sample'],
    conditional: true,
  ),
  SettingsEntry(
    'troubleshooting',
    'Run setup again',
    description: 'Profile, notifications and voice, one step at a time.',
    keywords: ['onboarding', 'welcome', 'tour', 'first run', 'setup'],
  ),
  SettingsEntry(
    'troubleshooting',
    'Run Space setup again',
    description: 'Capacity, who can join, uploads, retention and voice.',
    keywords: ['admin', 'first run', 'capacity', 'setup', 'wizard'],
    conditional: true,
  ),
  SettingsEntry(
    'about',
    'Automatic updates',
    description: 'Tell me at startup when a new version is available.',
    keywords: ['update', 'version'],
  ),
  SettingsEntry('about', 'Updates', keywords: ['version', 'changelog']),
];

bool _desktop() => isDesktopHost;

bool _mobile() => isIOSHost || isAndroidHost;

/// [entries] that exist here and sit on one of [paneIds].
List<SettingsEntry> settingsEntriesFor(
  Iterable<SettingsEntry> entries,
  Set<String> paneIds,
) => [
  for (final entry in entries)
    if (paneIds.contains(entry.pane) && (entry.available?.call() ?? true))
      entry,
];

/// [entries] matching [query], best first: a label starting with the query
/// beats a word in it, which beats a keyword, which beats the description.
List<SettingsEntry> searchSettings(
  String query,
  Iterable<SettingsEntry> entries,
) {
  final words = query.toLowerCase().trim().split(RegExp(r'\s+'));
  if (words.isEmpty || words.first.isEmpty) return const [];
  final scored = <(int, SettingsEntry)>[];
  for (final entry in entries) {
    var total = 0;
    for (final word in words) {
      final score = _score(word, entry);
      if (score == 0) {
        total = 0;
        break;
      }
      total += score;
    }
    if (total > 0) scored.add((total, entry));
  }
  scored.sort((a, b) {
    final byScore = b.$1.compareTo(a.$1);
    return byScore != 0 ? byScore : a.$2.label.compareTo(b.$2.label);
  });
  return [for (final (_, entry) in scored) entry];
}

int _score(String word, SettingsEntry entry) {
  final label = entry.label.toLowerCase();
  if (label.startsWith(word)) return 100;
  if (_wordStarts(label, word)) return 80;
  for (final keyword in entry.keywords) {
    if (keyword.startsWith(word) || _wordStarts(keyword, word)) return 70;
  }
  if (label.contains(word)) return 50;
  if (entry.keywords.any((k) => k.contains(word))) return 40;
  if (entry.description?.toLowerCase().contains(word) ?? false) return 30;
  return 0;
}

bool _wordStarts(String text, String word) =>
    text.split(RegExp(r'[^a-z0-9]+')).any((part) => part.startsWith(word));
