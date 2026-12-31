// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How the microphone is encoded, asked for in the answer our own encoder reads (decision 0185).
///
/// `RTCRtpSender.setParameters` moves nothing on Linux and Windows: the fork changes copies of the encodings.
library;

import 'dart:async';

import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_api/api.dart' show LogLevel;

import 'audio_publish_options.dart';
import 'audio_stats.dart';
import 'studio_link_guard.dart';

export 'audio_publish_options.dart' show kStudioMicrophoneBitrate;

/// A rate, and whether Opus runs as for music, which libwebrtc ties to two channels.
class MicrophoneSound {
  const MicrophoneSound(this.bitsPerSecond, {required this.music});

  static const voice = MicrophoneSound(kMicrophoneBitrate, music: false);
  static const studio = MicrophoneSound(kStudioMicrophoneBitrate, music: true);
  static const studioWeakLink =
      MicrophoneSound(kStudioWeakLinkBitrate, music: true);

  final int bitsPerSecond;
  final bool music;

  @override
  bool operator ==(Object other) =>
      other is MicrophoneSound &&
      other.bitsPerSecond == bitsPerSecond &&
      other.music == music;
  @override
  int get hashCode => Object.hash(bitsPerSecond, music);
}

final _rate = RegExp('^b=(?:AS|TIAS):');
final _opus = RegExp(r'^a=rtpmap:(\d+) opus/', caseSensitive: false);

/// [answer] with every voice section asking for [sound].
///
/// A section the server marked stereo is a screen share's audio and stays as it is.
String withMicrophoneSound(String answer, MicrophoneSound sound) {
  final sections = [<String>[]];
  for (final line in answer.split('\r\n')) {
    if (line.startsWith('m=')) sections.add([]);
    sections.last.add(line);
  }
  return [
    for (final section in sections)
      ...takesVoice(section) ? _asking(section, sound) : section,
  ].join('\r\n');
}

/// Whether [section] of an answer takes the microphone.
bool takesVoice(List<String> section) =>
    section.isNotEmpty &&
    section.first.startsWith('m=audio') &&
    !section.any((l) => l.startsWith('a=fmtp:') && l.contains('stereo=1'));

Iterable<String> _asking(List<String> section, MicrophoneSound sound) sync* {
  final payload = section.map(_opus.firstMatch).nonNulls.firstOrNull?.group(1);
  final parameters = 'a=fmtp:$payload ';
  final described = section.any((l) => l.startsWith(parameters));
  // The rate line belongs before the first attribute.
  var rated = false;
  for (final line in section) {
    if (_rate.hasMatch(line)) continue;
    if (!rated && line.startsWith('a=')) {
      yield 'b=TIAS:${sound.bitsPerSecond}';
      rated = true;
    }
    final stereo = sound.music && line.startsWith(parameters);
    yield stereo ? '$line;stereo=1' : line;
    if (sound.music && !described && _opus.hasMatch(line)) {
      yield '${parameters}stereo=1';
    }
  }
}

/// A connection whose encoder can be told again how to sound.
abstract interface class MicrophoneSoundTarget {
  Future<void> applySound();
}

/// Which sound the microphone should have, and the connections that send it.
class LiveMicrophoneSound {
  LiveMicrophoneSound({required this.open, required this.diag});

  /// Whether a published microphone is open. A new encoder starts the recording again, muted or not.
  final bool Function() open;
  final void Function(String line, {LogLevel level}) diag;

  final _targets = <MicrophoneSoundTarget>{};
  bool _studio = false;
  bool _weakLink = false;
  StudioLinkGuard _guard = StudioLinkGuard();

  bool get studio => _studio;

  MicrophoneSound get _wanted => !_studio
      ? MicrophoneSound.voice
      : _weakLink
          ? MicrophoneSound.studioWeakLink
          : MicrophoneSound.studio;

  /// The sound for a connection that has [current], or null for one without any yet.
  MicrophoneSound soundAfter(MicrophoneSound? current) {
    final next = _wanted;
    if (current == null || current.music == next.music || open()) return next;
    return current;
  }

  void add(MicrophoneSoundTarget target) => _targets.add(target);
  void remove(MicrophoneSoundTarget target) => _targets.remove(target);

  Future<void> setStudio(bool on) {
    _studio = on;
    _weakLink = false;
    _guard = StudioLinkGuard();
    return catchUp();
  }

  /// Takes what the far end reports about the microphone, to spare a link that cannot carry it.
  void noteSent(AudioSendSample sample) {
    if (_studio) unawaited(setWeakLink(_guard.read(sample, DateTime.now())));
  }

  /// Sends less while the link cannot carry the full rate.
  Future<void> setWeakLink(bool weak) {
    if (weak == _weakLink) return Future.value();
    _weakLink = weak;
    if (_studio) {
      diag('voice: studio rate ${_wanted.bitsPerSecond ~/ 1000} kbps');
    }
    return catchUp();
  }

  /// An unmute lets through what waited for the microphone to open.
  void onRoomEvent(lk.RoomEvent event) {
    if (event is lk.TrackUnmutedEvent &&
        event.participant is lk.LocalParticipant) {
      unawaited(catchUp());
    }
  }

  /// Brings every connection in line with the sound wanted now.
  Future<void> catchUp() async {
    for (final target in _targets.toList()) {
      await target.applySound();
    }
  }
}
