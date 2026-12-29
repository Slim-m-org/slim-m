// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one answer to "is this timeout still running".
library;

import 'package:clock/clock.dart';

/// Whether a timeout ending at [until] (Unix milliseconds) still holds.
bool timeoutActive(int? until) =>
    until != null && until > clock.now().millisecondsSinceEpoch;
