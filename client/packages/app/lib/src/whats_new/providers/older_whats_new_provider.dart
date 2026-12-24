// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The what's-new entries that are not compiled into the app.
library;

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import '../whats_new_content.dart';

const olderWhatsNewAsset = 'assets/whats_new/older_entries.json';

final whatsNewAssetBundleProvider = Provider<AssetBundle>((ref) => rootBundle);

/// Oldest first. Stays failed until invalidated, which is what a retry does.
final olderWhatsNewProvider = FutureProvider<List<WhatsNewEntry>>((ref) async {
  final bundle = ref.watch(whatsNewAssetBundleProvider);
  try {
    final data = await bundle.load(olderWhatsNewAsset);
    // Not loadString: past 50 KB it decodes in another isolate, which a widget test never finishes.
    return parseWhatsNewEntries(utf8.decode(Uint8List.sublistView(data)));
  } catch (error, stack) {
    AppLog.warning(
      LogTag.ui,
      'Could not load the older release notes',
      error: error,
      stack: stack,
    );
    rethrow;
  }
});

List<WhatsNewEntry> parseWhatsNewEntries(String source) => [
  for (final entry in jsonDecode(source) as List<dynamic>)
    WhatsNewEntry(
      version: (entry as Map<String, dynamic>)['version'] as String,
      headline: entry['headline'] as String,
      points: [
        for (final point in entry['points'] as List<dynamic>)
          WhatsNewPoint(
            (point as Map<String, dynamic>)['body'] as String,
            warn: point['warn'] as bool? ?? false,
          ),
      ],
    ),
];
