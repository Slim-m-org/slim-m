// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// glibc's `malloc_trim`, called off the interface thread.
library;

import 'dart:ffi';
import 'dart:isolate';

/// Takes tens of milliseconds, so it has an isolate of its own. False without glibc.
Future<bool> trimFreedMemory() => Isolate.run(trimHere);

/// Not a leaf call, so the other isolates can still collect garbage meanwhile.
bool trimHere() {
  final process = DynamicLibrary.process();
  if (!process.providesSymbol('malloc_trim')) return false;
  process.lookupFunction<Int32 Function(Size), int Function(int)>(
      'malloc_trim')(0);
  return true;
}
