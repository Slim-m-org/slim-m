// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

/// A browser database is claimed while it is opened, see `database_claim.dart`.
Future<Future<void> Function()> claimDatabaseFile(String fileName) async =>
    () async {};
