// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Any colour for a role: what the picker behind the row sends, and how the
/// colour is previewed there.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/settings/screens/admin/role_display_tab.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';
import '../../support/colour_picking.dart';
import '../members/roles_config_harness.dart';

api.Role _role({int? color, int? rgb, bool takesAnyColour = true}) => api.Role(
  id: 'role-mod',
  name: 'Mod',
  permissions: 0,
  isEveryone: false,
  createdAt: 0,
  color: color,
  colorRgb: rgb,
  takesAnyColour: takesAnyColour,
);

Future<ConfigHarness> _open(
  WidgetTester tester,
  api.Role role, {
  bool locked = false,
  Size size = const Size(900, 900),
}) async {
  final h = ConfigHarness(
    handler: (r) => switch ((r.method, r.url.path)) {
      ('PATCH', _) => jsonOk(roleJson('role-mod', 'Mod')),
      _ => null,
    },
  );
  await h.pump(
    tester,
    RoleDisplayTab(role: role, locked: locked),
    size: size,
  );
  return h;
}

Future<void> _save(WidgetTester tester) =>
    tapAndPump(tester, find.widgetWithText(AppButton, 'Save changes'));

void main() {
  testWidgets('a typed colour code is sent exactly, once saved', (
    tester,
  ) async {
    final h = await _open(tester, _role(color: 3));
    await pickHex(tester, 'Role colour', '#ff0000');
    expect(h.writes, isEmpty);
    expect(find.text('#FF0000'), findsOneWidget);

    await _save(tester);
    expect(h.writes.single.body, {'color_rgb': 0xFF0000});
  });

  testWidgets('cancelling the picker changes nothing', (tester) async {
    await _open(tester, _role(color: 3));
    await openColourRow(tester, 'Role colour');
    await tester.enterText(hexField, '#ff0000');
    await tapAndPump(tester, find.text('Cancel'));
    expect(find.text('#FF0000'), findsNothing);
    expect(find.text('Save changes'), findsNothing);
  });

  testWidgets('no colour takes an exact one away', (tester) async {
    final h = await _open(tester, _role(color: 10, rgb: 0));
    await openColourRow(tester, 'Role colour');
    await tapAndPump(tester, find.bySemanticsLabel('No colour'));
    await _save(tester);
    expect(h.writes.single.body, {'color': null});
  });

  testWidgets('going back to the colour it has leaves nothing to save', (
    tester,
  ) async {
    await _open(tester, _role(color: 6, rgb: 0xFF0000));
    await pickHex(tester, 'Role colour', '#123456');
    expect(find.text('1 unsaved change'), findsOneWidget);
    await pickHex(tester, 'Role colour', 'FF0000');
    expect(find.text('Save changes'), findsNothing);
  });

  testWidgets('the picker says where a colour is shown lighter or darker', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _open(tester, _role(color: 10, rgb: 0));
    expect(find.textContaining('Preview'), findsNothing);
    await openColourRow(tester, 'Role colour');
    expect(find.bySemanticsLabel('Preview, Dark, shown lighter'), findsOne);
    expect(find.bySemanticsLabel('Preview, Light'), findsOne);
    expect(find.text('Shown lighter on dark.'), findsOne);

    await tester.enterText(hexField, '#FFFF00');
    await pumpFrames(tester);
    expect(find.bySemanticsLabel('Preview, Light, shown darker'), findsOne);
    expect(find.text('Shown darker on light.'), findsOne);

    await tester.enterText(hexField, '#C0392B');
    await pumpFrames(tester);
    final light = tester.getRect(find.bySemanticsLabel(RegExp('^Preview, L')));
    final dark = tester.getRect(find.bySemanticsLabel(RegExp('^Preview, D')));
    expect(dark.top, light.top);
    expect(dark.right, lessThan(light.left));
    semantics.dispose();
  });

  testWidgets('the keyboard alone opens the picker and takes a colour', (
    tester,
  ) async {
    final h = await _open(tester, _role());
    final row = find.text('Colour');
    Focus.of(tester.element(row)).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await pumpFrames(tester, frames: 20);
    await tester.enterText(hexField, '#123456');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await pumpFrames(tester, frames: 20);
    await _save(tester);
    expect(h.writes.single.body, {'color_rgb': 0x123456});
  });

  testWidgets('a role out of reach shows its colour and no way to change it', (
    tester,
  ) async {
    await _open(tester, _role(color: 6, rgb: 0xFF0000), locked: true);
    expect(find.text('#FF0000'), findsOneWidget);
    await openColourRow(tester, 'Role colour');
    expect(hexField, findsNothing);
  });
}
