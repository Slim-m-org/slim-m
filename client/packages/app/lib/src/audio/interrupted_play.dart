// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one error a browser raises for a sound that was stopped while starting.
library;

/// Whether [error] is the `AbortError` of a `play()` that a pause, or a new
/// source, cut off. Plain Dart, so the browser's real error can be checked.
bool isInterruptedPlay(Object error) {
  final text = error.toString();
  return text.startsWith('AbortError') && text.contains('interrupted');
}
