// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The page is told when it is hidden or shown, and never before it has loaded
/// (decision 0149): a message sent to a frame still on about:blank is lost.
@TestOn('browser')
library;

import 'dart:js_interop';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/modules/widgets/web_app_frame_web.dart';
import 'package:web/web.dart' as web;

// Repeats what it hears to its parent, as a game's page does once its script runs.
const _page =
    'data:text/html,<script>addEventListener("message",e=>parent.postMessage("heard:"+JSON.stringify(e.data),"*"))</script>';

@JS('eval')
external void _eval(String code);

void main() {
  // The frame is made by the widget and put in the page by Flutter's platform view, which a test has no host for.
  setUp(
    () => _eval(
      'if(!window.__o){window.__o=document.createElement.bind(document);'
      'document.createElement=(n,o)=>{const e=window.__o(n,o);'
      'if(String(n).toLowerCase()=="iframe")window.__f=e;return e;}}',
    ),
  );

  Future<List<String>> heardWhile(
    WidgetTester tester,
    Future<void> Function() body,
  ) async {
    final heard = <String>[];
    final listener = ((web.MessageEvent e) {
      final data = e.data.dartify();
      if (data is String && data.startsWith('heard:')) heard.add(data);
    }).toJS;
    web.window.addEventListener('message', listener);
    await body();
    web.window.removeEventListener('message', listener);
    return heard;
  }

  Widget frame({required bool hidden, bool covered = false}) => Directionality(
    textDirection: TextDirection.ltr,
    child: SizedBox(
      width: 300,
      height: 200,
      child: WebAppFrame(
        key: const ValueKey('frame'),
        url: _page,
        hidden: hidden,
        covered: covered,
      ),
    ),
  );

  Future<void> wait(WidgetTester tester, int ms) async {
    await tester.runAsync(
      () => Future<void>.delayed(Duration(milliseconds: ms)),
    );
    await tester.pump();
  }

  const hiddenMessage = 'heard:{"type":"slimm:visible","visible":false}';
  const shownMessage = 'heard:{"type":"slimm:visible","visible":true}';

  for (final beforeLoad in [true, false]) {
    testWidgets(
      'a page hidden ${beforeLoad ? 'before' : 'after'} its load is told once',
      (tester) async {
        final heard = await heardWhile(tester, () async {
          await tester.pumpWidget(frame(hidden: false));
          await tester.pump();
          _eval(
            'if(window.__f && !window.__f.isConnected) document.body.append(window.__f)',
          );
          if (!beforeLoad) await wait(tester, 800);
          await tester.pumpWidget(frame(hidden: true));
          await wait(tester, 1000);
        });
        expect(heard, [hiddenMessage]);
      },
    );
  }

  testWidgets('a page hidden and shown again hears both, and a covered one too', (
    tester,
  ) async {
    final heard = await heardWhile(tester, () async {
      await tester.pumpWidget(frame(hidden: false));
      await tester.pump();
      _eval(
        'if(window.__f && !window.__f.isConnected) document.body.append(window.__f)',
      );
      await wait(tester, 800);
      await tester.pumpWidget(frame(hidden: false, covered: true));
      await wait(tester, 300);
      await tester.pumpWidget(frame(hidden: false));
      await wait(tester, 300);
    });
    expect(heard, [hiddenMessage, shownMessage]);
  });

  testWidgets('a page that is shown all along hears nothing', (tester) async {
    final heard = await heardWhile(tester, () async {
      await tester.pumpWidget(frame(hidden: false));
      await tester.pump();
      _eval(
        'if(window.__f && !window.__f.isConnected) document.body.append(window.__f)',
      );
      await wait(tester, 800);
    });
    expect(heard, isEmpty);
  });
}
