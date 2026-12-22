// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A send whose text went back into the composer, because it was a command that cannot run.
class CommandRefused implements Exception {
  const CommandRefused(this.reason);

  /// The whole sentence to show beside the text.
  final String reason;

  @override
  String toString() => reason;
}
