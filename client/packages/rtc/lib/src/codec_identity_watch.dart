// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One log line when a track's encoder or decoder changes, such as a
/// hardware encoder falling back to OpenH264 halfway through a share.
library;

import 'call_stats.dart';

/// The encoder or decoder one sample names, and whether it is power efficient.
class CodecIdentity {
  const CodecIdentity(this.implementation, this.powerEfficient);

  /// Every distinct name the layers report, joined: simulcast layers can differ.
  final String implementation;

  /// `yes`, `no`, `mixed` across layers, or null when no layer says.
  final String? powerEfficient;

  static CodecIdentity? of(VideoStatsSample sample) {
    final names = <String>{
      for (final s in sample.streams)
        if (s.implementation case final name?) name,
    };
    if (names.isEmpty) return null;
    final flags = <bool>{
      for (final s in sample.streams)
        if (s.powerEfficient case final flag?) flag,
    };
    final efficient = switch (flags.length) {
      0 => null,
      1 => flags.single ? 'yes' : 'no',
      _ => 'mixed',
    };
    return CodecIdentity(names.join(', '), efficient);
  }

  @override
  bool operator ==(Object other) =>
      other is CodecIdentity &&
      other.implementation == implementation &&
      other.powerEfficient == powerEfficient;

  @override
  int get hashCode => Object.hash(implementation, powerEfficient);
}

/// Remembers each track's codec identity and logs only when it changes.
class CodecIdentityWatch {
  CodecIdentityWatch({required this.log});

  final void Function(String line) log;
  final _seen = <String, CodecIdentity>{};

  void observe(VideoStatsSample sample) {
    final now = CodecIdentity.of(sample);
    if (now == null) return;
    final before = _seen[sample.key];
    if (before == now) return;
    _seen[sample.key] = now;
    final efficient = '(power efficient: ${now.powerEfficient ?? '?'})';
    final subject = _subject(sample);
    log(before == null
        ? '$subject: ${now.implementation} $efficient'
        : '$subject changed: ${before.implementation} -> '
            '${now.implementation} $efficient');
  }

  /// Forgets every track whose key is not in [live], so a new share logs its first codec again.
  void forgetExcept(Set<String> live) =>
      _seen.removeWhere((key, _) => !live.contains(key));
}

String _subject(VideoStatsSample s) => s.local
    ? 'Encoder for ${s.source.name}'
    : 'Decoder for ${s.source.name} from ${s.identity}';
