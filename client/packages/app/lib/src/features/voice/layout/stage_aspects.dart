// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The real aspect of each share on the stage, steadied so the layout does not re-run on every frame of a resize.
library;

import 'stage_content.dart';

/// The tallest and widest shapes a share's tile takes; beyond them the tile is letterboxed.
const double stageMinAspect = 9 / 16;
const double stageMaxAspect = 32 / 9;

/// Frame shapes within this fraction of 16:9 snap to it, so ordinary shares keep the default layout.
const double _snapTolerance = 0.03;
const double _step = 0.1;

/// [raw] clamped to the stage's limits and rounded so small size changes land on the same value.
double steadyStageAspect(double raw) {
  if (!raw.isFinite || raw <= 0) return stageDefaultAspect;
  final clamped = raw.clamp(stageMinAspect, stageMaxAspect);
  if ((clamped - stageDefaultAspect).abs() / stageDefaultAspect <
      _snapTolerance) {
    return stageDefaultAspect;
  }
  return ((clamped / _step).round() * _step).clamp(
    stageMinAspect,
    stageMaxAspect,
  );
}

/// Holds the steadied aspect per stage item id; an unreported id is 16:9.
class StageAspects {
  final Map<String, double> _byId = {};

  double? operator [](String id) => _byId[id];

  /// Whether [raw] changed the steadied aspect of [id].
  bool report(String id, double raw) {
    final next = steadyStageAspect(raw);
    if (_byId[id] == next) return false;
    _byId[id] = next;
    return true;
  }

  void retainOnly(Iterable<String> ids) {
    final keep = ids.toSet();
    _byId.removeWhere((id, _) => !keep.contains(id));
  }
}
