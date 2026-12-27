// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Help panes' part of the settings search index, Troubleshooting and
/// About slim-m; see `settings_index.dart`.
library;

import 'settings_index.dart';

const helpSettingsIndex = <SettingsEntry>[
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
  SettingsEntry(
    'about',
    'Picture credits',
    description: 'Who made the pictures in the themes.',
    keywords: ['license', 'licence', 'photo', 'author', 'copyright'],
  ),
];
