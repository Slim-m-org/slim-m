// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A Space's shared themes as the server answers for them, and two themes the
/// app ships, for tests of the theme screens.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

Uint8List get forestPicture =>
    File('test/fixtures/background_forest.png').readAsBytesSync();

const treatment = ThemePicture(dim: 0.7, vignette: true, blur: 0);

ThemeDocument themeDoc(
  String name, {
  AppTokens tokens = AppTokens.forest,
  String base = 'forest',
  String author = '',
  ThemePicture? picture,
}) => ThemeDocument.of(
  tokens,
  name: name,
  author: author,
  base: base,
  brightness: base == 'light' ? Brightness.light : Brightness.dark,
  picture: picture,
);

/// A shared theme as `GET /space/themes` lists it.
Map<String, dynamic> shared(
  String id,
  ThemeDocument document, {
  String author = 'ren',
}) => sharedFile(
  id,
  document.name,
  document.withoutPictureData().toJson(),
  author: author,
  hasPicture: document.picture != null,
);

Map<String, dynamic> sharedFile(
  String id,
  String name,
  Map<String, dynamic> file, {
  String author = 'ren',
  bool hasPicture = false,
}) => {
  'id': id,
  'name': name,
  'author_id': author,
  'author_name': author == 'self' ? 'Self' : 'Ren',
  'created_at': 1,
  'has_picture': hasPicture,
  'theme': file,
};

class FakeThemeSpace {
  FakeThemeSpace({
    this.permissions = 0,
    this.owner = false,
    this.defaultId,
    List<Map<String, dynamic>>? themes,
  }) : themes = themes ?? [];

  final int permissions;
  final bool owner;
  String? defaultId;
  final List<Map<String, dynamic>> themes;
  final calls = <String>[];

  /// The last theme file posted.
  Map<String, dynamic>? posted;

  bool listFails = false;

  /// Whether this server keeps where a picture sits; older ones refuse it.
  bool keepsPlacement = true;

  /// Answers a share with this instead of keeping it.
  http.Response? refusesShare;
  bool refusesDefault = false;

  /// Holds every answer to a list until a test completes it.
  Completer<void>? listGate;

  bool pictureFails = false;

  api.Me get me => api.Me(
    id: 'self',
    username: 'self',
    displayName: 'Self',
    createdAt: 0,
    permissions: permissions,
    isOwner: owner,
  );

  List<String> get changes => [
    for (final call in calls)
      if (!call.startsWith('GET')) call,
  ];

  Future<http.Response> answer(http.Request request) async {
    final path = request.url.path;
    calls.add('${request.method} $path');
    switch (request.method) {
      case 'GET' when path == '/space/themes':
        await listGate?.future;
        if (listFails) return http.Response('', 500);
        return jsonHttpResponse({
          'themes': themes,
          'default_theme_id': defaultId,
        });
      case 'GET' when path == '/version':
        return jsonHttpResponse({
          'name': 'slimm-server',
          'version': '1.0.0',
          'protocol': 1,
          'capabilities': [if (keepsPlacement) 'theme_picture_placement'],
        });
      case 'GET' when path.endsWith('/picture'):
        if (pictureFails) return http.Response('', 500);
        return http.Response.bytes(
          forestPicture,
          200,
          headers: {'content-type': 'image/png'},
        );
      case 'POST' when path == '/space/themes':
        if (refusesShare case final refusal?) return refusal;
        final file = jsonDecode(request.body) as Map<String, dynamic>;
        posted = file;
        final added = sharedFile(
          'new${themes.length}',
          file['name'] as String,
          _withoutData(file),
          author: 'self',
          hasPicture: (file['backdrop'] as Map?)?['picture'] != null,
        );
        themes.add(added);
        return jsonHttpResponse(added, 201);
      case 'PUT' when path == '/space/default-theme':
        if (refusesDefault) return http.Response('', 500);
        defaultId =
            (jsonDecode(request.body) as Map<String, dynamic>)['theme_id']
                as String?;
      case 'DELETE' when path.startsWith('/space/themes/'):
        final id = path.split('/').last;
        themes.removeWhere((t) => t['id'] == id);
        if (defaultId == id) defaultId = null;
    }
    return http.Response('', 204);
  }

  /// The server lists a picture's treatment without its bytes.
  Map<String, dynamic> _withoutData(Map<String, dynamic> file) =>
      parseThemeJson(file).document!.withoutPictureData().toJson();
}

/// The set the app ships, cut to two: Dusk with a picture and Linen, light and
/// without one. It says which files were read.
class ShippedThemes extends CachingAssetBundle {
  ShippedThemes({this.withoutPictures = false, this.broken = false});

  final bool withoutPictures;
  final bool broken;
  final read = <String>[];

  static final dusk = themeDoc(
    'Dusk',
    tokens: AppTokens.mocha,
    base: 'catppuccin',
    author: 'slim-m',
    picture: treatment,
  );
  static final linen = themeDoc(
    'Linen',
    tokens: AppTokens.light.copyWith(surfaceRaised: const Color(0xFFFFFDF8)),
    base: 'light',
    author: 'slim-m',
  );

  static const _index = {
    'version': 1,
    'themes': [
      {
        'id': 'dusk',
        'name': 'Dusk',
        'brightness': 'dark',
        'theme': 'dusk/theme.json',
        'picture': {
          'file': 'dusk/picture.webp',
          'preview': 'dusk/preview.webp',
          'width': 2560,
          'height': 1440,
          'range': ['#0A140A', '#C8DCC8'],
          'focus': [0.5, 0.5],
        },
        'credit': {
          'title': 'Trees',
          'author': 'A Photographer',
          'year': '1901',
          'source': 'https://example.org/trees',
          'licence': 'Public domain',
          'licence_url': 'https://example.org/pd',
          'changes': 'Cropped.',
        },
      },
      {
        'id': 'linen',
        'name': 'Linen',
        'brightness': 'light',
        'theme': 'linen/theme.json',
        'picture': null,
        'credit': null,
      },
    ],
  };

  @override
  Future<ByteData> load(String key) async {
    final name = key.replaceFirst('assets/themes/', '');
    read.add(name);
    final bytes = switch (name) {
      'index.json' when !broken => utf8.encode(jsonEncode(_index)),
      'dusk/theme.json' => utf8.encode(dusk.toJsonText()),
      'linen/theme.json' => utf8.encode(linen.toJsonText()),
      'dusk/picture.webp' ||
      'dusk/preview.webp' when !withoutPictures => forestPicture,
      _ => throw FlutterError('No asset $key.'),
    };
    return ByteData.sublistView(Uint8List.fromList(bytes));
  }
}
