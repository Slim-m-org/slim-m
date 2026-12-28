// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A browser bounds its own requests; see `signal_check_limit_io.dart`.
library;

T withConnectLimit<T>(Duration limit, T Function() body) => body();
