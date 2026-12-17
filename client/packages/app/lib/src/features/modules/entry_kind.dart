// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a pick from the slash menu, the apps menu or the palette will do.
///
/// Decided by kind alone; no module or bot is named here. The icon and words
/// live in `widgets/entry_kind_style.dart` so this stays pure Dart.
library;

enum EntryKind {
  /// Opens an app for the channel.
  app,

  /// Runs a module or bot command.
  command,

  /// Types text into the composer and nothing else.
  insertText,
}
