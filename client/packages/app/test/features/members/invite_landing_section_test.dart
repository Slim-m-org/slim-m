// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The admin controls for the invite landing card: saving the description,
/// uploading and removing the banner, and the failure shape. The live
/// preview above them is in `invite_landing_banner_test.dart`.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/messages/widgets/system_photo_picker.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/features/messages/widgets/attachment_picker.dart';
import 'package:slimm_app/src/features/messages/widgets/image_drop_zone.dart';
import 'package:slimm_app/src/features/members/widgets/invite_landing_card.dart';
import 'package:slimm_app/src/features/members/widgets/invite_landing_section.dart';
import 'package:slimm_app/src/widgets/space_icon.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../composer/composer_harness.dart' show FakePlatformFile;
import '../../support/fake_api.dart';

const _tokens = TokenPair(
  userId: 'user-1',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

// A 1x1 PNG: real enough for the crop sheet to lay itself out.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

const _json = {'content-type': 'application/json'};

class _Server {
  String name = 'Hearth Home';
  String description = '';
  int? banner;
  int? icon;
  final calls = <String>[];
  Object? lastPatch;
  int uploadStatus = 200;

  http.Response handle(http.Request r) {
    calls.add('${r.method} ${r.url.path}');
    switch ((r.method, r.url.path)) {
      case ('GET', '/space/settings'):
        return http.Response(_settings(), 200, headers: _json);
      case ('PATCH', '/space/settings'):
        lastPatch = jsonDecode(r.body);
        final patch = lastPatch as Map;
        name = (patch['name'] as String?) ?? name;
        description = (patch['description'] as String?) ?? description;
        return http.Response(_settings(), 200, headers: _json);
      case ('POST', '/space/banner'):
        if (uploadStatus != 200) {
          return http.Response(
            jsonEncode({'error': 'unsupported banner type'}),
            uploadStatus,
            headers: _json,
          );
        }
        banner = 7;
        return http.Response(
          jsonEncode({'banner_updated_at': 7}),
          200,
          headers: _json,
        );
      case ('DELETE', '/space/banner'):
        banner = null;
        return http.Response('', 204);
      case ('POST', '/space/icon'):
        icon = 9;
        return http.Response(
          jsonEncode({'icon_updated_at': 9}),
          200,
          headers: _json,
        );
      case ('DELETE', '/space/icon'):
        icon = null;
        return http.Response('', 204);
      case ('GET', '/space/icon'):
        return http.Response.bytes(_png, 200);
      case ('GET', '/version'):
        return http.Response(
          jsonEncode({'name': 'Home', 'version': '1', 'protocol': 1}),
          200,
          headers: _json,
        );
      case ('GET', '/members'):
        return http.Response('[]', 200, headers: _json);
      default:
        return http.Response('{}', 404, headers: _json);
    }
  }

  String _settings() => jsonEncode({
    'name': name,
    'join_policy': 'invite',
    'totp_policy': 'optional',
    'description': description,
    'banner_updated_at': banner,
    'icon_updated_at': icon,
  });
}

Future<void> _pump(
  WidgetTester tester,
  _Server server,
  double width, {
  Future<FakePlatformFile?> Function()? picker,
  int permissions = 0,
}) async {
  tester.view.physicalSize = Size(width, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final file = FakePlatformFile('b.png', Uint8List.fromList(_png));
  final container = ProviderContainer(
    overrides: [
      systemPhotoPickerAvailableProvider.overrideWithValue(false),
      liveEventsProvider.overrideWithValue(const Stream.empty()),
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
      attachmentPickerProvider.overrideWith(
        (ref, source) => picker ?? () async => file,
      ),
      mockApiOverride((request) async => server.handle(request)),
      myPermissionsProvider.overrideWithValue(permissions),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const Scaffold(
          body: SingleChildScrollView(child: InviteLandingSection()),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder get _descriptionInput => find.byWidgetPredicate(
  (w) => w is AppInput && w.semanticLabel == 'Description',
);

Finder get _nameField => find.descendant(
  of: find.byWidgetPredicate(
    (w) => w is AppInput && w.semanticLabel == 'Space name',
  ),
  matching: find.byType(TextField),
);

Finder get _descriptionField =>
    find.descendant(of: _descriptionInput, matching: find.byType(TextField));

Finder _button(String semanticLabel) => find.byWidgetPredicate(
  (w) =>
      (w is FocusableTapTarget && w.semanticLabel == semanticLabel) ||
      (w is AppButton && w.semanticLabel == semanticLabel) ||
      (w is AppIconButton && w.semanticLabel == semanticLabel),
);

/// Image decoding finishes on the real clock, so alternate real waiting with
/// pumps until the awaited call has gone out.
Future<void> _untilCalled(
  WidgetTester tester,
  _Server server,
  String call,
) async {
  for (var i = 0; i < 50 && !server.calls.contains(call); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

/// The pick is decode-checked on the real clock before the crop sheet opens.
Future<void> _untilCrop(WidgetTester tester) async {
  for (
    var i = 0;
    i < 50 && find.text('Crop your picture').evaluate().isEmpty;
    i++
  ) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

void main() {
  for (final width in [390.0, 1280.0]) {
    testWidgets(
      'saving a description sends only it, behind one save bar at $width',
      (tester) async {
        final server = _Server();
        await _pump(tester, server, width);
        expect(find.text('Save changes'), findsNothing);
        expect(find.byType(InviteLandingCard), findsOneWidget);

        await tester.enterText(_descriptionField, '  A small home server. ');
        await tester.pump();
        expect(find.text('1 unsaved change'), findsOneWidget);
        await tester.tap(find.widgetWithText(AppButton, 'Save changes'));
        await tester.pumpAndSettle();

        expect(server.lastPatch, {'description': 'A small home server.'});
        expect(find.text('Save changes'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('name and description save together from the one bar', (
    tester,
  ) async {
    final server = _Server();
    await _pump(tester, server, 1280);
    await tester.enterText(_nameField, 'Hearth');
    await tester.enterText(_descriptionField, 'Cosy.');
    await tester.pump();
    expect(find.text('2 unsaved changes'), findsOneWidget);
    await tester.tap(find.widgetWithText(AppButton, 'Save changes'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(server.lastPatch, {'name': 'Hearth', 'description': 'Cosy.'});

    await tester.enterText(_nameField, 'Other');
    await tester.pump();
    await tester.tap(find.widgetWithText(AppButton, 'Discard'));
    await tester.pump();
    expect(find.text('Save changes'), findsNothing);
  });

  for (final label in ['banner', 'Space picture']) {
    testWidgets('a picker that throws says so for the $label', (tester) async {
      final server = _Server();
      await _pump(
        tester,
        server,
        390,
        picker: () async => throw StateError('permission denied'),
      );
      await tester.tap(_button('Choose $label'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Could not open that photo.'), findsOneWidget);
      expect(server.calls.where((c) => c.startsWith('POST')), isEmpty);
    });
  }

  testWidgets('choosing a banner uploads it and offers to remove it', (
    tester,
  ) async {
    final server = _Server();
    await _pump(tester, server, 390);
    expect(_button('Remove banner'), findsNothing);
    await tester.tap(_button('Choose banner'));
    await _untilCalled(tester, server, 'POST /space/banner');
    expect(server.calls, contains('POST /space/banner'));
    expect(_button('Replace banner'), findsOneWidget);

    await tester.tap(_button('Remove banner'));
    await tester.pumpAndSettle();
    expect(server.calls, contains('DELETE /space/banner'));
    expect(_button('Choose banner'), findsOneWidget);
    expect(find.byType(AspectRatio), findsNothing);
  });

  testWidgets('banner and icon sit above the name', (tester) async {
    await _pump(tester, _Server(), 390);
    final banner = tester.getRect(_button('Choose banner'));
    final icon = tester.getRect(_button('Choose Space picture'));
    expect(banner.bottom, lessThan(icon.top));
    expect(icon.bottom, lessThan(tester.getRect(_nameField).top));
  });

  testWidgets('the preview offers a banner to somebody who may set one', (
    tester,
  ) async {
    final server = _Server();
    await _pump(tester, server, 390, permissions: Perm.manageServer);
    await tester.tap(_button('Add a banner'));
    await _untilCalled(tester, server, 'POST /space/banner');
    expect(_button('Add a banner'), findsNothing);
  });

  testWidgets('nobody else is offered a banner slot', (tester) async {
    await _pump(tester, _Server(), 390);
    expect(_button('Add a banner'), findsNothing);
  });

  testWidgets('a refused banner shows a persistent error, not a toast', (
    tester,
  ) async {
    final server = _Server()..uploadStatus = 400;
    await _pump(tester, server, 390);
    await tester.tap(_button('Choose banner'));
    await _untilCalled(tester, server, 'POST /space/banner');
    expect(find.byType(AppErrorState), findsOneWidget);
    expect(_button('Choose banner'), findsOneWidget);
  });

  testWidgets('cancelling the icon crop uploads nothing', (tester) async {
    final server = _Server();
    await _pump(tester, server, 390);
    await tester.tap(_button('Choose Space picture'));
    await _untilCrop(tester);
    expect(find.text('Crop your picture'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(server.calls, isNot(contains('POST /space/icon')));
    expect(_button('Choose Space picture'), findsOneWidget);
  });

  testWidgets('a cropped icon uploads, previews and can be removed', (
    tester,
  ) async {
    final server = _Server();
    await _pump(tester, server, 1280);
    await tester.tap(_button('Choose Space picture'));
    await _untilCrop(tester);
    await tester.tap(find.text('Use picture'));
    await _untilCalled(tester, server, 'POST /space/icon');
    expect(server.calls, contains('POST /space/icon'));
    expect(_button('Replace Space picture'), findsOneWidget);

    await tester.tap(_button('Remove Space picture'));
    await tester.pumpAndSettle();
    expect(server.calls, contains('DELETE /space/icon'));
    expect(_button('Choose Space picture'), findsOneWidget);
    expect(find.byType(SpaceIcon), findsNothing);
  });

  for (final width in [390.0, 1280.0]) {
    testWidgets(
      'picture rows keep their buttons on a line and on the card inset at $width',
      (tester) async {
        final server = _Server()
          ..banner = 7
          ..icon = 9;
        await _pump(tester, server, width);
        final field = tester.getRect(_descriptionInput);
        for (final name in ['banner', 'Space picture']) {
          final choose = tester.getRect(_button('Replace $name'));
          final remove = tester.getRect(_button('Remove $name'));
          expect(remove.center.dy, closeTo(choose.center.dy, 0.5));
          expect(remove.right, field.right);
          expect(remove.width, lessThan(choose.width), reason: 'a compact X');
        }
        expect(
          tester.getRect(_button('Replace banner')).left,
          tester.getRect(_button('Replace Space picture')).left,
        );
      },
    );
  }

  testWidgets('a description of emoji stops at the server cap, counted', (
    tester,
  ) async {
    const family =
        '\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}';
    await _pump(tester, _Server(), 390);
    await tester.enterText(_descriptionField, family * 100);
    await tester.pump();

    final typed = tester.widget<TextField>(_descriptionField).controller!.text;
    expect(typed.runes.length, InputLimits.spaceDescription);
    expect(
      find.text(
        '${InputLimits.spaceDescription}/${InputLimits.spaceDescription}',
      ),
      findsOneWidget,
    );
  });

  testWidgets('the description field is multi-line', (tester) async {
    await _pump(tester, _Server(), 390);
    final field = tester.widget<TextField>(_descriptionField);
    expect(field.minLines, 2);
    expect(field.maxLines, 4);
  });

  testWidgets('a picture dropped on the banner row uploads like a picked one', (
    tester,
  ) async {
    final server = _Server();
    await _pump(tester, server, 1280);
    final zone = tester.widget<ImageDropZone>(
      find.byWidgetPredicate(
        (w) => w is ImageDropZone && w.label == 'Drop to set the banner',
      ),
    );
    zone.onImage(Uint8List.fromList(_png), 'banner.png');
    await _untilCalled(tester, server, 'POST /space/banner');
    expect(server.calls, contains('POST /space/banner'));
  });

  testWidgets('a refused drop says why in the section', (tester) async {
    await _pump(tester, _Server(), 1280);
    final zone = tester.widget<ImageDropZone>(
      find.byWidgetPredicate(
        (w) => w is ImageDropZone && w.label == 'Drop to set the Space picture',
      ),
    );
    zone.onRejected('Drop one PNG, JPEG or WebP picture.');
    await tester.pumpAndSettle();
    expect(find.text('Drop one PNG, JPEG or WebP picture.'), findsOneWidget);
    expect(find.byType(AppErrorState), findsOneWidget);
  });
}
