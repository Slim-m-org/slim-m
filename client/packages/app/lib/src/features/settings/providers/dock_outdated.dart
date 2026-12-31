// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which installed modules their source now lists another version of.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/admin_providers.dart';

/// A module to update and the community source it is updated from; null is the official one.
typedef DockOutdated = ({api.DockIndexEntry entry, String? source});

/// Every installed module its own source now lists a different version of.
///
/// Different rather than newer: the registry is the authority on what a
/// space may install, and comparing semver here would invent an opinion the
/// install route does not share (it refuses anything but the current
/// manifest, see `installDockModule`). A rolled-back registry is therefore
/// an update too, which is the honest reading of "match the marketplace".
///
/// Community sources count the same way their rows' badges do: a module is
/// outdated in a source only if it was installed from that very source, and
/// it is updated from there.
List<DockOutdated> outdatedDockModules(DockCatalog catalog) => [
  for (final entry in catalog.entries)
    if (_isBehind(catalog, entry, null)) (entry: entry, source: null),
  for (final section in catalog.sections)
    if (!section.failed)
      for (final entry in section.entries)
        if (_isBehind(catalog, entry, section.source.repo))
          (entry: entry, source: section.source.id),
];

/// Installed from [repo] (null for the official source) at another version; a withdrawn one is not offered.
bool _isBehind(DockCatalog catalog, api.DockIndexEntry entry, String? repo) {
  final installed = catalog.installedFor(entry.id);
  return installed != null &&
      !entry.isWithdrawn &&
      installed.sourceRepo == repo &&
      installed.version != entry.version;
}

/// Whether the module list was opened since Space settings were. The catalogue
/// asks every source, too much to load for a number beside an entry.
final modulesSeenProvider = StateProvider.autoDispose<bool>((ref) => false);

/// How many modules have an update, once the list was opened; zero before.
final moduleUpdateCountProvider = Provider.autoDispose<int>((ref) {
  if (!ref.watch(modulesSeenProvider)) return 0;
  final catalog = ref.watch(dockCatalogProvider).valueOrNull;
  return catalog == null ? 0 : outdatedDockModules(catalog).length;
});
