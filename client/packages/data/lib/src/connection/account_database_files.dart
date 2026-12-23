// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The databases of accounts that were added after the first, by name.
library;

/// The only shape the app gives such a file: `slimm-` and a UUIDv7.
final _generated = RegExp(
  r'^slimm-[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
);

const _extension = '.sqlite';

/// Whether the app itself made up [fileName], so a file nobody names any more may be deleted.
///
/// Never true for the default `slimm.sqlite`, for a copy set aside, or for anything a person put there.
bool isGeneratedDatabaseFile(String fileName) =>
    fileName.endsWith(_extension) &&
    _generated.hasMatch(
      fileName.substring(0, fileName.length - _extension.length),
    );
