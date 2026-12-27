// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The themes the editor's Start from offers: every one the Themes page lists.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import 'theme_gallery.dart';

class ThemeEditorSource {
  const ThemeEditorSource(this.key, this.label, this.document);

  final String key;
  final String label;
  final ThemeDocument document;
}

final themeEditorSourcesProvider =
    Provider.autoDispose<List<ThemeEditorSource>>(
      (ref) => [
        for (final entry in ref.watch(themeGalleryProvider).all)
          if (entry.slot != null)
            ThemeEditorSource(entry.id, entry.name, entry.copyable!),
      ],
    );
