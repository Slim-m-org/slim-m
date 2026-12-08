// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Reads this process's `/proc/self/stat` line where one exists.
library;

import 'dart:io';

String? readProcStatLine() {
  try {
    return File('/proc/self/stat').readAsStringSync();
  } on FileSystemException {
    return null;
  }
}
