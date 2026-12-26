// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The bundled theme set: each one passes the theme file checks, stays readable
/// over its own picture without the app raising the fade, and has its licence.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/background/providers/app_background_controller.dart'
    show backgroundMaxSide, backgroundMaxSourcePixels;
import 'package:slimm_app/src/features/background/providers/background_tone.dart';
import 'package:slimm_design_system/design_system.dart';

const _root = 'assets/themes';
const _maxPictureBytes = 350 * 1024;
const _maxPreviewBytes = 30 * 1024;
const _maxSetBytes = 3500 * 1024;

/// What the index's hex rounding and a decoder's rounding may differ by.
const _dimSlack = 0.005;

final _themes = [
  for (final entry
      in (jsonDecode(File('$_root/index.json').readAsStringSync())
              as Map<String, dynamic>)['themes']
          as List)
    entry as Map<String, dynamic>,
];

String _id(Map<String, dynamic> entry) => entry['id'] as String;

ThemeDocument _document(Map<String, dynamic> entry) {
  final parsed = parseThemeFile(
    File('$_root/${entry['theme']}').readAsStringSync(),
  );
  expect(parsed.problems, isEmpty, reason: _id(entry));
  return parsed.document!;
}

Color _hex(Object? text) =>
    Color(0xFF000000 | int.parse((text! as String).substring(1), radix: 16));

/// Every colour text is set in, on both kinds of pane and at every height,
/// over the darkest and the brightest spot of the picture.
void _expectReadable(ThemeDocument document, PictureRange tone) {
  final t = document.tokens;
  final style = AppBackgroundStyle.readable(t, document.picture!, tone);
  final veil = AppBackgroundVeil(style: style, base: t.surfaceBase);
  final panes = [
    veil.panel(t.surfaceSunken),
    for (var i = 0; i <= 20; i++) veil.chat(t.surfaceBase, i / 20),
  ];
  for (final spot in [tone.darkest, tone.lightest]) {
    final layer = Color.lerp(spot, t.surfaceBase, style.layerDim)!;
    for (final MapEntry(key: role, value: text) in {
      'primary': t.textPrimary,
      'secondary': t.textSecondary,
      'accent': t.accent,
      'danger': t.dangerText,
      'warning': t.warnText,
    }.entries) {
      for (final pane in panes) {
        expect(
          contrastRatio(text, Color.alphaBlend(pane, layer)),
          greaterThanOrEqualTo(4.5),
          reason: role,
        );
      }
    }
  }
}

void main() {
  test('ten themes with their own ids and names, at least three light', () {
    expect(_themes, hasLength(10));
    expect(_themes.map(_id).toSet(), hasLength(10));
    expect(_themes.map((t) => t['name']).toSet(), hasLength(10));
    expect(
      _themes.where((t) => t['brightness'] == 'light').length,
      greaterThanOrEqualTo(3),
    );
  });

  test('every folder is in the index and in the pubspec', () {
    final folders = [
      for (final d in Directory(_root).listSync().whereType<Directory>())
        d.uri.pathSegments.lastWhere((s) => s.isNotEmpty),
    ];
    expect(folders, unorderedEquals(_themes.map(_id)));
    final pubspec = File('pubspec.yaml').readAsLinesSync();
    for (final id in folders) {
      expect(pubspec, contains('    - $_root/$id/'));
    }
  });

  for (final entry in _themes) {
    final id = _id(entry);
    final picture = entry['picture'] as Map<String, dynamic>?;

    test('$id passes the format and contrast checks', () {
      final document = _document(entry);
      expect(document.name, entry['name']);
      expect(document.author, 'slim-m');
      expect(document.brightness.name, entry['brightness']);
      expect(document.picture != null, picture != null);
      expect(document.picture?.data, isNull);
    });

    test('$id has a licence exactly when it has a picture', () {
      final licences = File('$_root/LICENSES.md').readAsStringSync();
      final credit = entry['credit'] as Map<String, dynamic>?;
      expect(credit != null, picture != null);
      expect(licences.contains('## $id\n'), picture != null);
      if (credit == null) return;
      final section = licences.split('## $id\n')[1].split('\n## ').first;
      for (final key in const [
        'title',
        'author',
        'year',
        'source',
        'licence',
        'licence_url',
        'changes',
      ]) {
        expect(credit[key], isNotEmpty, reason: key);
        expect(section, contains(credit[key]), reason: key);
      }
      expect(section, matches(RegExp('`[0-9a-f]{64}`')));
    });

    if (picture == null) continue;

    testWidgets('$id reads over its picture at the fade it asks for', (
      tester,
    ) async {
      final document = _document(entry);
      final file = File('$_root/${picture['file']}');
      final prepared = await tester.runAsync(
        () => prepareBackground(
          file.readAsBytesSync(),
          maxSide: backgroundMaxSide,
          maxSourcePixels: backgroundMaxSourcePixels,
        ),
      );
      expect(prepared, isNotNull);
      final range = picture['range'] as List;
      final focus = document.picture!.focus;
      expect(picture['focus'], [focus.dx, focus.dy]);
      for (final tone in [
        prepared!.range,
        PictureRange(_hex(range[0]), _hex(range[1])),
      ]) {
        expect(
          minimumBackgroundDim(document.tokens, tone),
          lessThanOrEqualTo(document.picture!.dim + _dimSlack),
        );
        _expectReadable(document, tone);
      }
      expect(file.lengthSync(), lessThanOrEqualTo(_maxPictureBytes));
      expect(
        File('$_root/${picture['preview']}').lengthSync(),
        lessThanOrEqualTo(_maxPreviewBytes),
      );
    });
  }

  test('the whole set stays small', () {
    final bytes = Directory(_root)
        .listSync(recursive: true)
        .whereType<File>()
        .fold(0, (sum, f) => sum + f.lengthSync());
    expect(bytes, lessThanOrEqualTo(_maxSetBytes));
  });
}
