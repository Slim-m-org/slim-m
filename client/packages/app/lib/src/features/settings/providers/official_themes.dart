// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The themes slim-m makes, shipped with the app so they work offline and in
/// every Space. Nothing here loads before a page asks for it.
library;

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show LogTag, reportFailure;
import 'package:slimm_design_system/design_system.dart';

const officialThemesFolder = 'assets/themes';

/// Whose picture an official theme shows, and what its licence asks to say.
class ThemeCredit {
  const ThemeCredit({required this.text, this.url});

  final String text;
  final String? url;
}

/// An official theme's picture as the index describes it.
class OfficialPictureInfo {
  const OfficialPictureInfo({
    required this.file,
    required this.preview,
    required this.range,
  });

  final String file;

  /// The small one a tile shows.
  final String preview;

  /// The darkest and lightest it gets, so nothing has to be measured.
  final PictureRange range;
}

class _Listed {
  const _Listed(this.id, this.file, this.picture, this.credit);

  final String id;
  final String file;
  final OfficialPictureInfo? picture;
  final ThemeCredit? credit;
}

class OfficialTheme {
  const OfficialTheme({
    required this.id,
    required this.document,
    this.picture,
    this.credit,
  });

  final String id;
  final ThemeDocument document;
  final OfficialPictureInfo? picture;
  final ThemeCredit? credit;
}

/// Swapped in tests for a bundle of their own.
final themeAssetsProvider = Provider<AssetBundle>((ref) => rootBundle);

final _indexProvider = FutureProvider<List<_Listed>>((ref) async {
  final bundle = ref.watch(themeAssetsProvider);
  try {
    final raw = jsonDecode(
      await bundle.loadString('$officialThemesFolder/index.json'),
    );
    return [
      for (final entry in (raw as Map<String, dynamic>)['themes'] as List)
        _listed(entry as Map<String, dynamic>),
    ];
  } catch (error, stack) {
    reportFailure(LogTag.ui, 'load the slim-m themes', error, stack);
    return const [];
  }
});

/// In the order the page shows them. One that cannot be read is left out, so
/// the page still opens.
final officialThemesProvider = FutureProvider<List<OfficialTheme>>((ref) async {
  final bundle = ref.watch(themeAssetsProvider);
  final listed = await ref.watch(_indexProvider.future);
  final read = await Future.wait([for (final t in listed) _read(bundle, t)]);
  return read.nonNulls.toList();
});

_Listed _listed(Map<String, dynamic> entry) {
  final picture = entry['picture'] as Map<String, dynamic>?;
  final credit = entry['credit'] as Map<String, dynamic>?;
  return _Listed(
    entry['id'] as String,
    entry['theme'] as String,
    picture == null ? null : _pictureInfo(picture),
    credit == null ? null : _credit(credit),
  );
}

OfficialPictureInfo _pictureInfo(Map<String, dynamic> picture) {
  final [dark as String, light as String] = picture['range'] as List;
  return OfficialPictureInfo(
    file: picture['file'] as String,
    preview: picture['preview'] as String,
    range: PictureRange(_colour(dark), _colour(light)),
  );
}

/// `#RRGGBB`, as the index writes a colour.
Color _colour(String hex) =>
    Color(0xFF000000 | int.parse(hex.substring(1), radix: 16));

ThemeCredit _credit(Map<String, dynamic> credit) => ThemeCredit(
  text:
      '${credit['title']} by ${credit['author']}, ${credit['year']}. '
      '${credit['licence']}. ${credit['changes']}',
  url: credit['source'] as String?,
);

Future<OfficialTheme?> _read(AssetBundle bundle, _Listed listed) async {
  try {
    final parsed = parseThemeFile(
      await bundle.loadString('$officialThemesFolder/${listed.file}'),
    );
    final document = parsed.document;
    if (document == null) throw FormatException(parsed.problems.join(' '));
    return OfficialTheme(
      id: listed.id,
      document: document,
      picture: listed.picture,
      credit: listed.credit,
    );
  } catch (error, stack) {
    reportFailure(
      LogTag.ui,
      'read the slim-m theme ${listed.id}',
      error,
      stack,
    );
    return null;
  }
}

/// What the index says of an official theme's picture; null when this
/// version of the app no longer ships it.
final officialPictureInfoProvider =
    FutureProvider.family<OfficialPictureInfo?, String>((ref, id) async {
      final listed = await ref.watch(_indexProvider.future);
      return listed.where((t) => t.id == id).firstOrNull?.picture;
    });

/// The bytes of one picture file from the index.
Future<Uint8List> loadOfficialPicture(AssetBundle bundle, String file) async {
  final data = await bundle.load('$officialThemesFolder/$file');
  return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}
