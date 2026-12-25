// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The real document title of a tab with unread conversations.
@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_platform/platform.dart';
import 'package:web/web.dart' as web;

void main() {
  test('unread conversations show in the tab title and clear again', () {
    web.document.title = 'slim-m';
    final tab = BrowserAttention();
    tab.setUnread(2);
    expect(web.document.title, '(2) slim-m');
    tab.setUnread(0);
    expect(web.document.title, 'slim-m');
  });

  test('a title the app sets later keeps the count', () async {
    web.document.title = 'slim-m';
    final tab = BrowserAttention();
    tab.setUnread(3);
    web.document.title = 'slim-m';
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(web.document.title, '(3) slim-m');
    tab.setUnread(0);
    expect(web.document.title, 'slim-m');
  });

  test('two signed-in accounts share the one title', () async {
    web.document.title = 'slim-m';
    final first = BrowserAttention(), second = BrowserAttention();
    // Checked first: two watchers of one title never let the page go on.
    expect(identical(first, second), isTrue);
    first.setUnread(1);
    second.setUnread(1);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(web.document.title, '(1) slim-m');
    second.setUnread(0);
    expect(web.document.title, 'slim-m');
  });
}
