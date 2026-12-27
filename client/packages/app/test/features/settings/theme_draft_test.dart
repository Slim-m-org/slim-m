// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The draft the editor works on: edits, the save gate and the fixes.
library;

import 'dart:ui' show Brightness, Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/providers/my_themes.dart';
import 'package:slimm_app/src/features/settings/providers/theme_draft.dart';
import 'package:slimm_app/src/features/settings/providers/theme_pictures.dart';
import 'package:slimm_design_system/design_system.dart';

import 'themes_fake_space.dart' show forestPicture;

ThemeDraft _draft([String base = 'dark']) =>
    ThemeDraft(ThemeEditorSeed.fromBase(base));

void main() {
  test('a copy of a built-in is valid and clean', () {
    for (final base in themeBases.keys) {
      final draft = _draft(base);
      expect(draft.canSave, isTrue, reason: base);
      expect(draft.dirty, isFalse);
    }
  });

  test('an edit makes it dirty and marking it saved cleans it', () {
    final draft = _draft()..setName('Dusk');
    expect(draft.dirty, isTrue);
    draft.markSaved(MyTheme(id: 'id-1', document: draft.document));
    expect(draft.dirty, isFalse);
    expect(draft.mineId, 'id-1');
  });

  test('a colour pick keeps an opacity token translucent', () {
    final draft = _draft();
    final before = draft.document.colours['accentRing']!;
    expect(before.a, lessThan(1));
    draft.setColour('accentRing', const Color(0xFF00FF00));
    expect(draft.document.colours['accentRing']!.a, before.a);
    draft.setColour('accent', const Color(0x80FF0000));
    expect(draft.document.colours['accent']!.a, 1);
  });

  test('opacity moves only alpha', () {
    final draft = _draft()..setOpacity('stripe', 0.25);
    expect(draft.document.colours['stripe']!.a, closeTo(0.25, 0.01));
    expect(
      draft.document.colours['stripe']!.toARGB32() & 0xFFFFFF,
      themeBases['dark']!.stripe.toARGB32() & 0xFFFFFF,
    );
  });

  test('failing contrast blocks saving until fixed', () {
    final draft = _draft()
      ..setColour('textPrimary', themeBases['dark']!.surfaceBase);
    expect(draft.failing, isNotEmpty);
    expect(draft.canSave, isFalse);
    draft.applyAllFixes();
    expect(draft.canSave, isTrue);
  });

  test('a name must have 1 to 40 characters', () {
    final draft = _draft();
    draft.setName('  ');
    expect(draft.nameValid, isFalse);
    expect(draft.canSave, isFalse);
    draft.setName('a' * 41);
    expect(draft.nameValid, isFalse);
    draft.setName('a' * 40);
    expect(draft.nameValid, isTrue);
  });

  test('startFrom takes the colours and mode, not the name', () {
    final draft = _draft()..setName('Mine');
    draft.startFrom(ThemeEditorSeed.fromBase('light').document);
    expect(draft.document.name, 'Mine');
    expect(draft.document.base, 'light');
    expect(draft.document.brightness, Brightness.light);
    expect(
      draft.document.colours['surfaceBase'],
      themeBases['light']!.surfaceBase,
    );
  });

  test('a saved file reads back as the same theme', () {
    final draft = _draft('forest')..setName('Pine');
    final parsed = parseThemeFile(draft.document.toJsonText());
    expect(parsed.problems, isEmpty);
    expect(parsed.document!.toJson(), draft.document.toJson());
  });

  test('a fix on a main colour moves the colours that follow it', () {
    final draft = _draft()..setColour('accent', const Color(0xFF1E6F68));
    expect(draft.document.colours['focusRing'], const Color(0xFF1E6F68));
    final check = draft.failing.firstWhere((c) => c.fg == 'accent');
    draft.applyFix(check);
    final accent = draft.document.colours['accent']!;
    expect(accent, isNot(const Color(0xFF1E6F68)));
    expect(draft.document.colours['accentFill'], accent);
    expect(draft.document.colours['focusRing'], accent);
    expect(draft.document.colours['accentRing']!.withValues(alpha: 1), accent);
  });

  test("one colour's Fix clears every check on that colour", () {
    final draft = _draft()..setColour('accent', const Color(0xFF1E6F68));
    expect(draft.failing.where((c) => c.fg == 'accent').length, greaterThan(1));
    draft.fixColour('accent');
    expect(draft.failing.where((c) => c.fg == 'accent'), isEmpty);
    expect(draft.failingColours, isNot(contains('accent')));
  });

  test('Fix all clears checks a linked fix uncovers', () {
    final base = themeBases['dark']!;
    final draft = _draft()
      ..setColour('textPrimary', base.surfaceBase)
      ..setColour('accent', const Color(0xFF1D2B33));
    expect(draft.failingColours, containsAll(['textPrimary', 'accent']));
    draft.applyAllFixes();
    expect(draft.failing, isEmpty);
    expect(draft.canSave, isTrue);
  });

  test('a seed names what it started from, or its preset', () {
    expect(_draft('forest').startedFrom, 'builtin:forest');
    final doc = ThemeEditorSeed.fromBase('light').document;
    expect(
      ThemeDraft(ThemeEditorSeed(doc, mineId: 'm')).startedFrom,
      'builtin:light',
    );
    expect(
      ThemeDraft(ThemeEditorSeed(doc, startedFrom: 'space:s1')).startedFrom,
      'space:s1',
    );
  });

  test('a picture is chosen, treated and removed, and each is a change', () {
    final draft = _draft();
    final chosen = ThemePictureData(forestPicture, PictureRange.worst);
    draft.choosePicture(chosen);
    expect((draft.dirty, draft.hasPicture), (true, true));
    expect(draft.document.picture!.dim, kBackgroundDefaultDim);
    draft.treatPicture(draft.document.picture!.copyWith(blur: 0.5));
    draft.startFrom(ThemeEditorSeed.fromBase('light').document);
    expect(draft.document.picture!.blur, 0.5, reason: 'Start from keeps it');
    draft.removePicture();
    expect((draft.document.picture, draft.hasPicture), (null, false));
  });
}
