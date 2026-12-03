// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The real phone shell with a fake photo library, for the composer panels'
/// bottom-edge and keyboard-space geometry.
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/composer/widgets/photo_library.dart';
import 'package:slimm_app/src/features/composer/widgets/staged_attachment_model.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../ui_snapshot_support.dart';

class SwatchPhotoLibrary implements PhotoLibrary {
  @override
  Future<PhotoAccess> requestAccess() async => PhotoAccess.full;
  @override
  Future<List<RecentPhoto>> recent(int n) async => [
    for (var i = 0; i < 60; i++) RecentPhoto('p$i'),
  ];
  @override
  Future<Uint8List?> thumbnail(String id, int pixels) async => null;
  @override
  Future<FileSource?> original(String id) async => null;
  @override
  Future<void> clearCache() async {}
  @override
  Future<void> manageLimited() async {}
}

const phoneSize = Size(390, 844);
const homeIndicator = 34.0;

/// Pumps `/channels/c-general` at an iPhone size with a home indicator inset.
Future<({ProviderContainer container, SlimmDatabase db})> openPhoneChannel(
  WidgetTester tester, {
  List<Override> extraOverrides = const [],
}) async {
  final fixture = await fixtureContainer(
    extraOverrides: [
      photoLibraryProvider.overrideWithValue(SwatchPhotoLibrary()),
      ...extraOverrides,
    ],
  );
  tester.view.physicalSize = phoneSize;
  tester.view.devicePixelRatio = 1.0;
  tester.view.padding = const FakeViewPadding(top: 59, bottom: homeIndicator);
  tester.view.viewPadding = tester.view.padding;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: fixture.container,
      child: MaterialApp.router(
        debugShowCheckedModeBanner: false,
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        routerConfig: fixtureRouter('/channels/c-general'),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  return fixture;
}
