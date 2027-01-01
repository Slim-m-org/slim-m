// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What search finds in Calls; see `settings_index.dart`.
library;

import '../../../routing/space_panes.dart';
import 'settings_index.dart';

const callsSettingsIndex = <SettingsEntry>[
  SettingsEntry(
    SpacePane.calls,
    'In calls',
    description: 'What members can do in a call.',
    keywords: ['voice', 'call settings'],
  ),
  SettingsEntry(
    SpacePane.calls,
    'Raised hands',
    description: 'When off, raised hands go down and nobody can raise one.',
    keywords: [
      'raised hands in calls',
      'hand',
      'raise hand',
      'raise your hand',
      'lower hand',
    ],
    gate: SettingsGate.raisedHandsSwitch,
    conditional: true,
  ),
  SettingsEntry(
    SpacePane.calls,
    'Soundboard',
    description: 'When off, the clips stay but nobody can play them.',
    keywords: ['soundboard in calls', 'sound', 'clips', 'audio', 'sfx'],
    conditional: true,
  ),
  SettingsEntry(
    SpacePane.calls,
    'Strong noise removal',
    description: 'For members who have not chosen their own.',
    keywords: [
      'noise suppression',
      'strong by default',
      'keyboard',
      'background noise',
    ],
  ),
  SettingsEntry(
    SpacePane.calls,
    'Allow encrypted calls',
    description: 'New voice channels start encrypted.',
    keywords: ['encrypted calls', 'encryption', 'private', 'lock', 'secure'],
    gate: SettingsGate.encryptedCalls,
    conditional: true,
  ),
  SettingsEntry(
    SpacePane.calls,
    'Silent members',
    description: 'Disconnects or moves members who stay silent in a call.',
    keywords: ['afk', 'afk timeout', 'afk channel', 'idle', 'away', 'inactive'],
  ),
  SettingsEntry(
    SpacePane.calls,
    'Transcripts',
    gate: SettingsGate.callListener,
    description: 'Which calls and voice messages are transcribed.',
    keywords: ['transcription', 'speech', 'listener'],
  ),
  SettingsEntry(
    SpacePane.calls,
    'Call transcripts',
    gate: SettingsGate.callListener,
    description: 'Kept with the call, for members who may view them.',
    keywords: ['transcription', 'captions', 'speech', 'listener', 'record'],
  ),
  SettingsEntry(
    SpacePane.calls,
    'Keep transcripts',
    gate: SettingsGate.callListener,
    description: 'Older call transcripts are deleted.',
    keywords: [
      'call transcript retention',
      'transcription',
      'delete',
      'history',
    ],
  ),
  SettingsEntry(
    SpacePane.calls,
    'Transcribe voice messages',
    gate: SettingsGate.callListener,
    description: 'Members read them without playing them.',
    keywords: ['transcript', 'speech', 'listener', 'audio'],
  ),
  SettingsEntry(
    SpacePane.calls,
    'Voice commands',
    gate: SettingsGate.callListener,
    description:
        'After "hey space": mark, clip, note, pause, play, kick or timeout.',
    keywords: ['use voice commands', 'mark', 'note', 'hey space', 'command'],
  ),
  SettingsEntry(
    SpacePane.calls,
    'Wake phrase',
    gate: SettingsGate.callListener,
    description: 'The phrase that starts a voice command.',
    keywords: ['hey space', 'voice commands'],
    conditional: true,
  ),
  SettingsEntry(
    SpacePane.calls,
    'Screen share quality',
    description: 'Maximum screen share resolution.',
    keywords: ['stream', 'resolution', '1080p'],
  ),
  // The rest is folded away, so a search opens the fold on the row it names.
  SettingsEntry(
    SpacePane.calls,
    'Video and connection',
    description: 'Limits for camera and screen share.',
    keywords: ['video limits'],
    conditional: true,
  ),
  SettingsEntry(
    SpacePane.calls,
    'Codec',
    description: 'Preferred codec for cameras and screen shares.',
    keywords: ['video limits', 'h264', 'vp8', 'software'],
    conditional: true,
  ),
  SettingsEntry(
    SpacePane.calls,
    'Maximum bitrate',
    description: 'Maximum bitrate for cameras and screen shares.',
    keywords: ['video limits', 'bandwidth', 'mbps'],
    conditional: true,
  ),
  SettingsEntry(
    SpacePane.calls,
    'Test uplink',
    description: 'Uploads about 40 MB, never during a call.',
    keywords: ['uplink test', 'upload', 'speed', 'bandwidth', 'connection'],
    conditional: true,
  ),
];
