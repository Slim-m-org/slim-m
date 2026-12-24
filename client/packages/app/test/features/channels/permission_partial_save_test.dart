// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Permissions saved in more than one write may not say nothing changed once a write has landed.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_app/src/features/channels/widgets/category_unsynced_notice.dart';
import 'package:slimm_app/src/features/settings/widgets/admin/channel_permissions_grid.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_data/data.dart';

import '../../support/async_wait.dart';
import 'category_private_fixture.dart';

/// Lets one write through; the next never leaves the device.
class _DroppingServer extends OverwriteServer {
  _DroppingServer(super.rows, {super.synced});

  var _writes = 0;

  @override
  Future<http.Response> handle(http.Request request) {
    if (request.method != 'GET' && _writes++ > 0) {
      throw const SocketException('Connection refused');
    }
    return super.handle(request);
  }
}

final _partly = find.textContaining('It may still have worked');

void main() {
  testWidgets('a grid save that removed a column, then lost the network', (
    tester,
  ) async {
    final server = _DroppingServer({
      '/channels/c1': [
        {'kind': 'role', 'id': 'mods', 'allow': Perm.viewChannel, 'deny': 0},
      ],
    });
    await pumpPrivate(
      tester,
      server,
      SizedBox(
        height: 800,
        child: ChannelPermissionsGrid(channel: privateChannel('c1', 'cat')),
      ),
      permissions: everyPermission,
    );
    await pumpFrames(tester);
    await tester.tap(find.bySemanticsLabel('Remove Mods from this grid'));
    await tester.tap(
      find.byKey(const ValueKey('cell:role:everyone:${Perm.sendMessages}')),
    );
    await pumpFrames(tester);
    await tester.tap(find.text('Save changes'));
    await pumpFrames(tester);

    expect(server.rows['/channels/c1'], isEmpty);
    expect(_partly, findsOneWidget);
  });

  testWidgets('a sync all that lost the network after the first', (
    tester,
  ) async {
    final server = _DroppingServer(
      {},
      synced: {'/categories/sub': false, '/channels/c1': false},
    );
    await pumpPrivate(
      tester,
      server,
      CategoryUnsyncedNotice(
        categoryId: 'cat',
        categoryName: 'Admin',
        subCategories: const [
          ChannelCategoryRow(id: 'sub', name: 'dev', position: 0),
        ],
        channels: [privateChannel('c1', 'cat')],
      ),
    );
    await waitUntil(tester, () => server.requests.length >= 2);
    await pumpFrames(tester);
    await tester.tap(find.text('Sync all'));
    await pumpFrames(tester);
    await tester.tap(find.text('Sync'));
    await pumpFrames(tester);

    expect(server.synced['/categories/sub'], isTrue);
    expect(_partly, findsOneWidget);
  });
}
