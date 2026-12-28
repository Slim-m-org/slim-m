// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A yes or no that belongs to one browser tab, so two tabs never share it.
library;

import 'tab_flag_io.dart' if (dart.library.js_interop) 'tab_flag_web.dart'
    as impl;

abstract interface class TabFlag {
  bool read();
  void write(bool value);
}

/// Null where there are no tabs, or the browser keeps nothing for this one.
TabFlag? tabFlag(String key) => impl.tabFlag(key);
