// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A browser gives one opaque error for every failed fetch, so nothing here can
/// say that a request never left.
library;

bool neverConnected(Object error) => false;
