// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How a running copy tells the others it has a database file open.
library;

export 'database_file_claim_stub.dart'
    if (dart.library.ffi) 'database_file_claim_native.dart';
