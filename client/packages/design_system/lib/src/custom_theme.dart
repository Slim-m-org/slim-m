// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The theme file (decision 0106): a full theme that can be exported, shared
/// through the Space store and applied on another device.
///
/// The checks mirror the server's `space_theme.rs`; a file that passes one
/// must pass the other.
library;

import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show Brightness;

import 'package:flutter/material.dart' show ThemeData;
import 'package:flutter/painting.dart';

import 'app_tokens.dart';
import 'custom_theme_checks.dart';

const themeFileFormat = 'slimm-theme';
const themeFileVersion = 1;
const themeNameMaxChars = 40;
const themePictureMaxBytes = 2 * 1024 * 1024;

/// The built-in presets a file names as its `base`, in the order Appearance lists them.
const themeBases = <String, AppTokens>{
  'dark': AppTokens.dark,
  'light': AppTokens.light,
  'trueBlack': AppTokens.trueBlack,
  'catppuccin': AppTokens.mocha,
  'softDark': AppTokens.soft,
  'forest': AppTokens.forest,
  'halloween': AppTokens.halloween,
};

const themeTokenKeys = [
  'surfaceSunken',
  'surfaceBase',
  'surfaceRaised',
  'borderSubtle',
  'borderStrong',
  'textPrimary',
  'textSecondary',
  'textDisabled',
  'accent',
  'accentFill',
  'accentOn',
  'accentSoft',
  'accentRing',
  'focusRing',
  'dangerText',
  'dangerBorder',
  'warnText',
  'warnSoft',
  'stripe',
];
const themeAlphaTokens = {'accentRing', 'warnSoft', 'stripe'};
const themeSurfaceTokens = ['surfaceSunken', 'surfaceBase', 'surfaceRaised'];

/// The picture settings of 0104, with the bytes when a file carries them.
class ThemePicture {
  const ThemePicture({
    required this.dim,
    required this.vignette,
    required this.blur,
    this.data,
  });

  final double dim;
  final bool vignette;
  final double blur;

  /// Null in a store listing, which carries `present: true` instead.
  final Uint8List? data;

  ThemePicture copyWith({
    double? dim,
    bool? vignette,
    double? blur,
    Uint8List? data,
  }) =>
      ThemePicture(
        dim: dim ?? this.dim,
        vignette: vignette ?? this.vignette,
        blur: blur ?? this.blur,
        data: data ?? this.data,
      );
}

class ThemeDocument {
  const ThemeDocument({
    required this.name,
    required this.author,
    required this.base,
    required this.brightness,
    required this.colours,
    this.effect,
    this.picture,
  });

  final String name;
  final String author;
  final String base;
  final Brightness brightness;
  final Map<String, Color> colours;
  final AppBackdrop? effect;
  final ThemePicture? picture;

  /// Code and status colours come from the preset, or the plain one of this file's brightness when the base is the other kind.
  AppTokens get _palette {
    final p = themeBases[base]!;
    final baseBrightness = ThemeData.estimateBrightnessForColor(p.surfaceBase);
    if (baseBrightness == brightness) return p;
    return brightness == Brightness.light ? AppTokens.light : AppTokens.dark;
  }

  /// The preset's tokens with this file's colours and backdrop effect.
  AppTokens get tokens {
    final p = _palette;
    Color c(String key) => colours[key]!;
    return AppTokens(
      surfaceSunken: c('surfaceSunken'),
      surfaceBase: c('surfaceBase'),
      surfaceRaised: c('surfaceRaised'),
      borderSubtle: c('borderSubtle'),
      borderStrong: c('borderStrong'),
      textPrimary: c('textPrimary'),
      textSecondary: c('textSecondary'),
      textDisabled: c('textDisabled'),
      accent: c('accent'),
      accentFill: c('accentFill'),
      accentOn: c('accentOn'),
      accentSoft: c('accentSoft'),
      accentRing: c('accentRing'),
      focusRing: c('focusRing'),
      status: p.status,
      dangerText: c('dangerText'),
      dangerBorder: c('dangerBorder'),
      warnText: c('warnText'),
      warnSoft: c('warnSoft'),
      stripe: c('stripe'),
      code: p.code,
      backdrop: effect,
    );
  }

  /// A document describing [tokens], for exporting the theme in use.
  factory ThemeDocument.of(
    AppTokens tokens, {
    required String name,
    required String author,
    required String base,
    required Brightness brightness,
    ThemePicture? picture,
  }) =>
      ThemeDocument(
        name: name,
        author: author,
        base: base,
        brightness: brightness,
        colours: {
          'surfaceSunken': tokens.surfaceSunken,
          'surfaceBase': tokens.surfaceBase,
          'surfaceRaised': tokens.surfaceRaised,
          'borderSubtle': tokens.borderSubtle,
          'borderStrong': tokens.borderStrong,
          'textPrimary': tokens.textPrimary,
          'textSecondary': tokens.textSecondary,
          'textDisabled': tokens.textDisabled,
          'accent': tokens.accent,
          'accentFill': tokens.accentFill,
          'accentOn': tokens.accentOn,
          'accentSoft': tokens.accentSoft,
          'accentRing': tokens.accentRing,
          'focusRing': tokens.focusRing,
          'dangerText': tokens.dangerText,
          'dangerBorder': tokens.dangerBorder,
          'warnText': tokens.warnText,
          'warnSoft': tokens.warnSoft,
          'stripe': tokens.stripe,
        },
        effect: tokens.backdrop,
        picture: picture,
      );

  ThemeDocument copyWith({
    String? name,
    String? author,
    String? base,
    Brightness? brightness,
    Map<String, Color>? colours,
    ThemePicture? picture,
    bool dropPicture = false,
  }) =>
      ThemeDocument(
        name: name ?? this.name,
        author: author ?? this.author,
        base: base ?? this.base,
        brightness: brightness ?? this.brightness,
        colours: colours ?? this.colours,
        effect: effect,
        picture: dropPicture ? null : picture ?? this.picture,
      );

  /// The same theme with the picture's bytes dropped, keeping its settings.
  ThemeDocument withoutPictureData() => ThemeDocument(
        name: name,
        author: author,
        base: base,
        brightness: brightness,
        colours: colours,
        effect: effect,
        picture: picture == null
            ? null
            : ThemePicture(
                dim: picture!.dim,
                vignette: picture!.vignette,
                blur: picture!.blur,
              ),
      );

  Map<String, dynamic> toJson() => {
        'format': themeFileFormat,
        'version': themeFileVersion,
        'name': name,
        'author': author,
        'base': base,
        'brightness': brightness == Brightness.light ? 'light' : 'dark',
        'tokens': {
          for (final key in themeTokenKeys)
            key: _hex(colours[key]!, themeAlphaTokens.contains(key)),
        },
        if (effect != null || picture != null)
          'backdrop': {
            'effect': effect?.name,
            if (picture != null)
              'picture': {
                if (picture!.data != null) 'data': base64Encode(picture!.data!),
                'dim': picture!.dim,
                'vignette': picture!.vignette,
                'blur': picture!.blur,
              },
          },
      };

  String toJsonText() => const JsonEncoder.withIndent('  ').convert(toJson());
}

/// The outcome of reading a file: a document, or every problem found.
class ThemeParse {
  const ThemeParse.ok(ThemeDocument this.document) : problems = const [];
  const ThemeParse.failed(this.problems) : document = null;

  final ThemeDocument? document;
  final List<String> problems;
}

String _hex(Color c, bool alpha) {
  final v = c.toARGB32();
  final rgb = (v & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase();
  if (!alpha) return '#$rgb';
  return '#${(v >> 24).toRadixString(16).padLeft(2, '0').toUpperCase()}$rgb';
}

Color? _parseColour(Object? text, bool alphaOk) {
  if (text is! String || !text.startsWith('#')) return null;
  final digits = text.substring(1);
  if (!RegExp(r'^[0-9a-fA-F]+$').hasMatch(digits)) return null;
  if (digits.length == 6) {
    return Color(0xFF000000 | int.parse(digits, radix: 16));
  }
  if (digits.length == 8 && alphaOk) return Color(int.parse(digits, radix: 16));
  return null;
}

ThemeParse parseThemeFile(String text) {
  final Object? raw;
  try {
    raw = jsonDecode(text);
  } on FormatException {
    return const ThemeParse.failed(['The file is not valid JSON.']);
  }
  return parseThemeJson(raw);
}

/// [checkContrast] false reads a theme that fails only the contrast floors,
/// for opening a copy in the editor where the failing checks can be fixed.
ThemeParse parseThemeJson(Object? raw, {bool checkContrast = true}) {
  if (raw is! Map<String, dynamic>) {
    return const ThemeParse.failed(['The file is not a theme.']);
  }
  final problems = <String>[];
  const known = {
    'format',
    'version',
    'name',
    'author',
    'base',
    'brightness',
    'tokens',
    'backdrop'
  };
  for (final key in raw.keys.where((k) => !known.contains(k))) {
    problems.add('Unknown key $key.');
  }
  if (raw['format'] != themeFileFormat || raw['version'] != themeFileVersion) {
    problems.add('Expected format $themeFileFormat version $themeFileVersion.');
  }
  final name = _text(raw['name'], 'name', 1, problems);
  final author = _text(raw['author'] ?? '', 'author', 0, problems);
  final base = raw['base'];
  if (base is! String || !themeBases.containsKey(base)) {
    problems.add('base must be one of ${themeBases.keys.join(', ')}.');
  }
  final brightness = switch (raw['brightness']) {
    'light' => Brightness.light,
    'dark' => Brightness.dark,
    _ => null,
  };
  if (brightness == null) problems.add('brightness must be light or dark.');
  final colours = _colours(raw['tokens'], problems);
  if (checkContrast && colours != null && problems.isEmpty) {
    _contrast(colours, problems);
  }
  final backdrop = _backdrop(raw['backdrop'], problems);
  if (problems.isNotEmpty) return ThemeParse.failed(problems);
  return ThemeParse.ok(
    ThemeDocument(
      name: name!,
      author: author!,
      base: base as String,
      brightness: brightness!,
      colours: colours!,
      effect: backdrop.$1,
      picture: backdrop.$2,
    ),
  );
}

String? _text(Object? value, String field, int min, List<String> problems) {
  if (value is! String) {
    problems.add('$field must be text.');
    return null;
  }
  final length = value.trim().runes.length;
  if (length < min || length > themeNameMaxChars) {
    problems.add('$field must be $min to $themeNameMaxChars characters.');
  }
  return value.trim();
}

Map<String, Color>? _colours(Object? raw, List<String> problems) {
  if (raw is! Map<String, dynamic>) {
    problems.add('tokens must be an object.');
    return null;
  }
  for (final key in raw.keys.where((k) => !themeTokenKeys.contains(k))) {
    problems.add('Unknown token $key.');
  }
  final colours = <String, Color>{};
  for (final key in themeTokenKeys) {
    if (!raw.containsKey(key)) {
      problems.add('Missing token $key.');
      continue;
    }
    final colour = _parseColour(raw[key], themeAlphaTokens.contains(key));
    if (colour == null) {
      problems.add('Token $key is not a valid colour.');
    } else {
      colours[key] = colour;
    }
  }
  return colours;
}

void _contrast(Map<String, Color> c, List<String> problems) {
  for (final check in themeContrastChecks(c).where((k) => !k.passes)) {
    problems.add(check.problem);
  }
}

(AppBackdrop?, ThemePicture?) _backdrop(Object? raw, List<String> problems) {
  if (raw == null) return (null, null);
  if (raw is! Map<String, dynamic>) {
    problems.add('backdrop must be an object.');
    return (null, null);
  }
  AppBackdrop? effect;
  final name = raw['effect'];
  if (name != null) {
    effect = AppBackdrop.values.where((e) => e.name == name).firstOrNull;
    if (effect == null) problems.add('Unknown backdrop effect $name.');
  }
  final picture = raw['picture'];
  if (picture == null) return (effect, null);
  if (picture is! Map<String, dynamic>) {
    problems.add('picture must be an object.');
    return (effect, null);
  }
  final dim = picture['dim'];
  final blur = picture['blur'];
  final vignette = picture['vignette'];
  if (dim is! num ||
      blur is! num ||
      vignette is! bool ||
      dim < 0 ||
      dim > 1 ||
      blur < 0 ||
      blur > 1) {
    problems.add(
        'picture dim and blur must be between 0 and 1, vignette true or false.');
    return (effect, null);
  }
  Uint8List? data;
  final text = picture['data'];
  if (text is String) {
    try {
      data = base64Decode(text);
    } on FormatException {
      problems.add('picture data must be base64.');
    }
    if (data != null && (data.isEmpty || data.length > themePictureMaxBytes)) {
      problems.add('picture must be 1 byte to 2 MiB.');
    }
  }
  return (
    effect,
    ThemePicture(
        dim: dim.toDouble(),
        vignette: vignette,
        blur: blur.toDouble(),
        data: data),
  );
}
