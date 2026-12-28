// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The waiting screen in each of its states, the list of people who wait, and
/// the Joining page, on a phone and a desktop window, light, dark and with
/// larger text.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/auth/screens/sign_in_screen.dart';
import 'package:slimm_app/src/features/join_wait/screens/join_wait_screen.dart';
import 'package:slimm_app/src/features/join_wait/widgets/join_requests_banner_host.dart';
import 'package:slimm_app/src/features/settings/screens/admin/joining_screen.dart';
import 'package:slimm_app/src/permissions.dart';

import '../support/join_server.dart';
import '../support/mock_app_version.dart';
import '../ui_snapshot_support.dart';

const _viewports = {'phone': Size(390, 844), 'desktop': Size(1280, 800)};

const _looks = {
  'light': (Brightness.light, 1.0),
  'dark': (Brightness.dark, 1.0),
  'large': (Brightness.light, 1.3),
};

typedef _Scene = ({
  JoinServer Function() serve,
  Widget page,
  String? tap,
  double? height,
});

_Scene _waits(JoinServer Function() serve, {String? tap}) =>
    (serve: serve, page: const JoinWaitScreen(), tap: tap, height: null);

JoinServer _moderated({int permissions = Perm.kickMembers | Perm.banMembers}) =>
    JoinServer(permissions: permissions)
      ..addWaiting('Ada Winter', invitedBy: 'Sam')
      ..addWaiting('Bo', reasons: ['returning'])
      ..addWaiting('Kim Alvarez', reasons: ['link', 'approval'])
      ..addWaiting('Lee', role: 'Admin', canAccept: false);

final _scenes = <String, _Scene>{
  'sign_up': (
    serve: () => JoinServer()
      ..ahead = const {
        'link': true,
        'link_providers': ['discord'],
        'approval': 'always',
      },
    page: const SignInScreen(),
    tap: 'Create an account instead',
    height: null,
  ),
  'wait_approval': _waits(() => JoinServer(steps: ['approval'])),
  'wait_rules': _waits(() => JoinServer(steps: ['rules', 'approval'])),
  'wait_link': _waits(() => JoinServer(steps: ['link'])),
  'wait_link_vain': _waits(
    () => JoinServer(steps: ['link', 'approval'])
      ..isLinked = true
      ..isNotFound = true,
  ),
  'wait_email': _waits(() => JoinServer(steps: ['email'])),
  'wait_code': _waits(() => JoinServer(steps: ['email'])..isCodeSent = true),
  'wait_unreachable': _waits(
    () => JoinServer(steps: ['approval'])..isDown = true,
  ),
  'wait_leave': _waits(() => JoinServer(steps: ['approval']), tap: 'Leave'),
  'banner': (
    serve: _moderated,
    page: const JoinRequestsBannerHost(
      child: Scaffold(body: Center(child: Text('The conversation'))),
    ),
    tap: null,
    height: null,
  ),
  'list': (
    serve: _moderated,
    page: const JoiningScreen(),
    tap: null,
    height: null,
  ),
  'turn_down': (
    serve: _moderated,
    page: const JoiningScreen(),
    tap: 'Turn down',
    height: null,
  ),
  'settings': (
    serve: () =>
        JoinServer(permissions: Perm.manageServer | Perm.kickMembers)
          ..checks['approval'] = true,
    page: const JoiningScreen(),
    tap: null,
    height: 1900,
  ),
};

void main() {
  setUpAll(loadRealFonts);
  setUpAll(mockAppVersion);

  for (final MapEntry(key: viewport, value: size) in _viewports.entries) {
    for (final MapEntry(key: look, value: (brightness, textScale))
        in _looks.entries) {
      testWidgets('joining, $viewport, $look', (tester) async {
        for (final MapEntry(key: name, value: scene) in _scenes.entries) {
          await pumpJoin(
            tester,
            scene.serve(),
            scene.page,
            size: Size(size.width, scene.height ?? size.height),
            brightness: brightness,
            textScale: textScale,
          );
          if (scene.tap case final label?) {
            await tester.tap(find.text(label).first);
            await settleJoin(tester);
          }
          await writeSnapshot(tester, 'joining_${name}_${viewport}_$look');
          expect(tester.takeException(), isNull, reason: name);
          await tester.pumpWidget(const SizedBox());
        }
      });
    }
  }
}
