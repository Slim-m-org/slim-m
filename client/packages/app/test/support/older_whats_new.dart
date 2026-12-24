// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Every what's-new entry, the asset's read from the file.
library;

import 'dart:io';

import 'package:slimm_app/src/whats_new/providers/older_whats_new_provider.dart';
import 'package:slimm_app/src/whats_new/whats_new_content.dart';

List<WhatsNewEntry> olderWhatsNewFromDisk() =>
    parseWhatsNewEntries(File(olderWhatsNewAsset).readAsStringSync());

List<WhatsNewEntry> allWhatsNewEntries() => [
  ...olderWhatsNewFromDisk(),
  ...recentWhatsNewEntries,
];
