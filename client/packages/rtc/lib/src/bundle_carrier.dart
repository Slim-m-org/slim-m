// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which media section must never be stopped (see docs/stopped-tracks.md).
library;

/// A section's mid, and the track id in its offer; null for one that sends no media.
typedef BundleCarrier = ({String mid, String? track});

final _bundle = RegExp(r'^a=group:BUNDLE (\S+)', multiLine: true);
final _sectionStart = RegExp(r'^m=', multiLine: true);
final _mid = RegExp(r'^a=mid:(\S+)', multiLine: true);
final _msid = RegExp(r'^a=msid:\S+ (\S+)', multiLine: true);

/// The section whose transport all the others use too, or null when each has its own.
BundleCarrier? bundleCarrierOf(String? offer) {
  final mid = _bundle.firstMatch(offer ?? '')?.group(1);
  if (mid == null) return null;
  final section = offer!.split(_sectionStart).skip(1).where(
        (section) => _mid.firstMatch(section)?.group(1) == mid,
      );
  final track =
      section.isEmpty ? null : _msid.firstMatch(section.first)?.group(1);
  return (mid: mid, track: track);
}
