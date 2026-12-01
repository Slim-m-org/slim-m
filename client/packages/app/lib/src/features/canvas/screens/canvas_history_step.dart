// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One undo step a feature defines for itself: it reverses and re-applies its own change.
library;

/// How a history step ended: done, failed and worth retrying, or pointless because its objects are gone.
enum StepOutcome { done, failed, gone }

class CanvasHistoryStep {
  const CanvasHistoryStep({required this.undo, required this.redo});

  final Future<StepOutcome> Function() undo;
  final Future<StepOutcome> Function() redo;
}
