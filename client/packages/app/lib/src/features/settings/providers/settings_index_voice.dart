// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Voice pane's half of the settings search index; see `settings_index.dart`.
library;

import 'package:slimm_platform/platform.dart';
import 'package:slimm_rtc/rtc.dart' show supportsInputGate;

import '../../../routing/routes.dart' show desktopPane;

import '../../voice/providers/share_cursor_support.dart';
import 'settings_index.dart';

const voiceSettingsIndex = <SettingsEntry>[
  SettingsEntry(
    desktopPane,
    'Hold a key to talk',
    description: 'Your mic indicator stays on in calls.',
    keywords: ['push to talk', 'ptt', 'keybind', 'hotkey'],
    conditional: true,
    available: _desktop,
  ),
  SettingsEntry(
    desktopPane,
    'Keybinds',
    keywords: ['shortcut', 'hotkey', 'keyboard'],
    conditional: true,
    available: _desktop,
  ),
  SettingsEntry(
    desktopPane,
    'Call keybinds',
    description: 'Mute, deafen and more from the keyboard.',
    keywords: ['shortcut', 'hotkey', 'global', 'background', 'mute', 'deafen'],
    conditional: true,
    available: _desktop,
  ),
  SettingsEntry(
    desktopPane,
    'Mute shortcut',
    keywords: ['mute', 'hotkey', 'keybind', 'global', 'remap'],
    conditional: true,
    available: _desktop,
  ),
  SettingsEntry(
    desktopPane,
    'Deafen shortcut',
    keywords: ['deafen', 'hotkey', 'keybind', 'global', 'remap'],
    conditional: true,
    available: _desktop,
  ),
  SettingsEntry(
    desktopPane,
    'Camera shortcut',
    keywords: ['camera', 'video', 'hotkey', 'keybind', 'remap'],
    conditional: true,
    available: _desktop,
  ),
  SettingsEntry(
    desktopPane,
    'Share shortcut',
    keywords: ['screen share', 'hotkey', 'keybind', 'remap'],
    conditional: true,
    available: _desktop,
  ),
  SettingsEntry(
    desktopPane,
    'Leave shortcut',
    keywords: ['hang up', 'call', 'hotkey', 'keybind', 'remap'],
    conditional: true,
    available: _desktop,
  ),
  SettingsEntry(
    desktopPane,
    'Reset keybinds',
    keywords: ['default', 'shortcut', 'hotkey'],
    conditional: true,
    available: _desktop,
  ),
  SettingsEntry(
    'voice',
    'Soundboard sounds',
    description: 'Hear clips people play in a call.',
    keywords: ['soundboard', 'clips', 'sfx', 'mute'],
  ),
  SettingsEntry(
    'voice',
    'Soundboard volume',
    description: 'How loud clips play for you.',
    keywords: ['soundboard', 'clips', 'sfx', 'loudness'],
  ),
  SettingsEntry(
    'voice',
    'Join with camera on',
    description: 'Calls still connect without a camera.',
    keywords: ['video', 'webcam'],
  ),
  SettingsEntry(
    'voice',
    'Mirror my view',
    description: 'Others always see you unmirrored.',
    keywords: ['video', 'webcam', 'flip', 'camera', 'selfie'],
  ),
  SettingsEntry(
    'voice',
    'Show captions',
    description: 'Turns captions on when a call is transcribed.',
    keywords: ['subtitles', 'transcript', 'live', 'deaf', 'hearing'],
  ),
  SettingsEntry(
    'voice',
    'Share device audio',
    description: 'Includes sound playing on this device.',
    keywords: ['screen share audio', 'system audio'],
  ),
  SettingsEntry(
    'voice',
    'Show my cursor',
    description: 'Viewers see your mouse pointer in the share.',
    keywords: ['mouse', 'pointer', 'cursor', 'hide', 'screen share', 'game'],
    conditional: true,
    available: shareCursorOffered,
  ),
  SettingsEntry(
    'voice',
    'Viewers draw on my screen',
    description: 'Their marks show on the screen you share for a few seconds.',
    keywords: ['annotate', 'draw', 'marks', 'screen share'],
  ),
  SettingsEntry(
    'voice',
    'Show call overlay',
    description: 'Lists who is in the call over your other windows.',
    keywords: [
      'overlay',
      'who is talking',
      'speaking',
      'corner',
      'position',
      'monitor',
      'screen',
    ],
    conditional: true,
  ),
  SettingsEntry(
    'voice',
    'Pause video in the background',
    description:
        "Stops your own previews when unfocused, others' video when minimised.",
    keywords: ['minimised', 'unfocused', 'cpu', 'battery'],
  ),
  SettingsEntry(
    'notifications',
    'Join and leave sounds',
    description: 'Off automatically in busy calls.',
    keywords: ['sound', 'chime', 'voice', 'call'],
  ),
  SettingsEntry(
    'notifications',
    'Incoming call sound',
    keywords: ['ring', 'ringtone', 'voice'],
  ),
  SettingsEntry(
    'notifications',
    'Music while alone',
    keywords: ['hold music', 'voice'],
  ),
  SettingsEntry('notifications', 'Call sounds', keywords: ['voice', 'audio']),
  SettingsEntry(
    'voice',
    'Microphone',
    description: 'Your input level while you are in a call.',
    keywords: ['mic', 'input', 'level', 'gate', 'sensitivity', 'threshold'],
  ),
  SettingsEntry(
    'voice',
    'Switch if mic stops working',
    description: 'Use another microphone when yours goes silent.',
    keywords: ['mic', 'fallback', 'silent', 'input', 'device'],
    conditional: true,
    available: _desktop,
  ),
  SettingsEntry(
    'voice',
    'Input device',
    keywords: ['microphone', 'mic', 'input', 'headset'],
  ),
  SettingsEntry(
    'voice',
    'Output device',
    keywords: ['speaker', 'output', 'headphones', 'headset'],
  ),
  SettingsEntry(
    'voice',
    'Speaker',
    keywords: ['output', 'headphones', 'headset', 'audio device'],
  ),
  SettingsEntry(
    'voice',
    'Watching quality',
    description: 'How sharp the video you watch is.',
    keywords: ['video quality', 'watching'],
  ),
  SettingsEntry(
    'voice',
    'Watch screen shares automatically',
    description: 'When off, a share stays hidden until you watch it.',
    keywords: ['screen share', 'stream', 'hide', 'auto watch'],
  ),
  SettingsEntry(
    'voice',
    'Watch cameras automatically',
    description: 'When off, a camera stays hidden until you watch it.',
    keywords: ['camera', 'webcam', 'hide', 'auto watch'],
  ),
  SettingsEntry(
    'voice',
    'Camera quality',
    description: 'Sharpness of the video you send.',
    keywords: ['webcam', 'video'],
  ),
  SettingsEntry(
    'voice',
    'Hardware acceleration',
    description: 'Use the GPU to encode your video when it can.',
    keywords: ['gpu', 'nvenc', 'h264', 'encoder', 'cpu'],
  ),
  SettingsEntry(
    'voice',
    'Resolution',
    keywords: ['screen share', 'stream', 'quality', '1080p', '720p'],
  ),
  SettingsEntry(
    'voice',
    'Frame rate',
    keywords: ['screen share', 'stream', 'fps', '60fps'],
  ),
  SettingsEntry(
    'voice',
    'Video',
    keywords: ['camera', 'webcam', 'video quality', 'watching'],
  ),
  SettingsEntry('voice', 'Screen share', keywords: ['stream', 'sharing']),
  SettingsEntry(
    'voice',
    'Call overlay',
    keywords: ['overlay'],
    conditional: true,
  ),
  SettingsEntry(
    'voice',
    'Noise suppression',
    description: 'Strong also removes keyboards, fans and room noise.',
    keywords: ['noise', 'background noise', 'keyboard', 'rnnoise', 'strong'],
    conditional: true,
    available: _inputGate,
  ),
  SettingsEntry(
    'voice',
    'Low delay',
    description: 'Others hear you sooner, with less noise removed.',
    keywords: ['latency', 'lag', 'delay', 'fast'],
    conditional: true,
    available: _inputGate,
  ),
];

bool _desktop() => isDesktopHost;

bool _inputGate() => supportsInputGate;
