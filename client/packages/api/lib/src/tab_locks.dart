// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Web Locks a browser tab holds for as long as it is open.
library;

/// Held in shared mode by every open tab, so counting it counts the tabs.
const tabOpenLock = 'slimm-tab-open';

/// Held as well by every tab that claims a local database before opening it.
///
/// A tab with [tabOpenLock] alone runs a build from before those claims, so
/// nothing says which database it has open.
const tabClaimsDatabaseLock = 'slimm-tab-claims-database';
