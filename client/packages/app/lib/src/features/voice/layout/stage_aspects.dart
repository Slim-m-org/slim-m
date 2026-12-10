// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The real aspect of each share on the stage, steadied so the layout does not re-run on every frame of a resize.
library;

import 'stage_content.dart';

/// The tallest and widest shapes a share's tile takes; beyond them the tile is letterboxed.
const double stageMinAspect = 9 / 16;
const double stageMaxAspect = 32 / 9;

/// Frame shapes within this fraction of 16:9 snap to it, so ordinary shares keep the default layout.
const double _snapTolerance = 0.03;

/// A new aspect replaces the stored one only when it differs by more than this fraction.
const double _holdTolerance = 0.02;

/// [raw] clamped to the stage's limits, with a shape near 16:9 snapped to it.
double steadyStageAspect(double raw) {
  if (!raw.isFinite || raw <= 0) return stageDefaultAspect;
  final clamped = raw.clamp(stageMinAspect, stageMaxAspect);
  if ((clamped - stageDefaultAspect).abs() / stageDefaultAspect <
      _snapTolerance) {
    return stageDefaultAspect;
  }
  return clamped.toDouble();
}

/// Holds the steadied aspect per stage item id; an unreported id is 16:9.
class StageAspects {
  final Map<String, double> _byId = {};

  double? operator [](String id) => _byId[id];

  /// Whether [raw] changed the steadied aspect of [id].
  bool report(String id, double raw) {
    final next = steadyStageAspect(raw);
    final held = _byId[id];
    if (held != null && (next - held).abs() / held <= _holdTolerance) {
      return false;
    }
    _byId[id] = next;
    return true;
  }

  void retainOnly(Iterable<String> ids) {
    final keep = ids.toSet();
    _byId.removeWhere((id, _) => !keep.contains(id));
  }
}
