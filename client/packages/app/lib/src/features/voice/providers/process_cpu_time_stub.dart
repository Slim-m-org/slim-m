// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Hosts without a file system have no stat line to read.
library;

String? readProcStatLine() => null;
