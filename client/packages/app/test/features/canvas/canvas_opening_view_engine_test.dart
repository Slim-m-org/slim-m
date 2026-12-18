// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The engine frames a canvas once: it settles on what loaded, follows a call that starts late, and never remembers a view the viewer did not choose.
library;

import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_commit_queue.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_engine.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_opening_view.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_view_memory.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../support/fake_api.dart';
import 'canvas_pane_harness.dart';

const _viewport = Size(1280, 720);
const _ada = VoiceParticipant(
  identity: 'ada',
  name: 'Ada',
  isSpeaking: false,
  isMuted: false,
  isLocal: false,
  isScreenSharing: false,
);

final _ref = Provider<Ref>((ref) => ref);

final _call = StateProvider<List<VoiceParticipant>>((ref) => const []);

Object _objects(Map<String, String> query, {required bool failPaging}) {
  if (failPaging && query.containsKey('cursor_seq')) {
    throw StateError('paging fails');
  }
  final object = canvasObjectJson('a', x: 2400);
  return {
    'objects': <Object>[object],
    'has_more': false,
    'latest_seq': 1,
  };
}

Object _get(String path, Map<String, String> query, {bool failPaging = false}) {
  if (path.endsWith('/canvas/media-slots')) return {'slots': <Object>[]};
  if (path.endsWith('/canvas/object-locks')) return {'object_ids': <Object>[]};
  if (path.endsWith('/canvas/ops')) {
    return {
      'ops': <Object>[],
      'latest_seq': 0,
      'has_more': false,
      'reset': false,
    };
  }
  if (path.endsWith('/canvas/objects')) {
    return _objects(query, failPaging: failPaging);
  }
  return <Object>[];
}

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 60));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late CanvasPaneFixture fixture;
  late ProviderContainer container;

  void boot({
    bool failPaging = false,
    List<VoiceParticipant> inCall = const [],
  }) {
    fixture = CanvasPaneFixture();
    container = fixture.container(
      extraOverrides: [
        _call.overrideWith((ref) => inCall),
        voiceParticipantsProvider.overrideWith((ref) => ref.watch(_call)),
        voiceFlagsProvider.overrideWith(
          (ref) => const VoiceFlags(channelId: 'c1'),
        ),
        mockApiOverride(
          (request) async => jsonResponse(
            _get(
              request.url.path,
              request.url.queryParameters,
              failPaging: failPaging,
            ),
          ),
        ),
      ],
    );
  }

  tearDown(() async {
    container.dispose();
    await fixture.events.close();
    await _settle();
  });

  Future<CanvasEngine> open({bool touch = false}) async {
    final sub = container.listen(canvasEngineProvider('c1'), (_, _) {});
    addTearDown(sub.close);
    final engine = container.read(canvasEngineProvider('c1').notifier);
    engine.document.setViewport(_viewport);
    if (touch) {
      engine.commits.add(
        CanvasCommit(id: 's', x: 0, y: 0, w: 10, h: 10, props: const {}),
      );
    }
    await _settle();
    return engine;
  }

  test(
    'a call that starts after the canvas opened moves to the shared area',
    () async {
      boot();
      final engine = await open();
      engine.document.setCamera(engine.document.camera);
      container.read(_call.notifier).state = const [_ada];
      await container.pump();
      expect(engine.document.isFitted, isTrue);
    },
  );

  test(
    'a call that starts after the viewer moved leaves the view alone',
    () async {
      boot();
      final engine = await open();
      final moved = engine.document.camera.copyWith(
        zoom: engine.document.camera.zoom * 1.5,
      );
      engine.document.setCamera(moved);
      container.read(_call.notifier).state = const [_ada];
      await container.pump();
      expect(engine.document.camera, moved);
    },
  );

  test(
    'a call that starts after the viewer drew leaves the view alone',
    () async {
      boot();
      final engine = await open(touch: true);
      final before = engine.document.camera;
      container.read(_call.notifier).state = const [_ada];
      await container.pump();
      expect(engine.document.camera, before);
      expect(engine.document.isFitted, isFalse);
    },
  );

  test(
    'an untouched canvas opened in a call is not remembered as a chosen fit',
    () async {
      boot(inCall: const [_ada]);
      final sub = container.listen(canvasEngineProvider('c1'), (_, _) {});
      final engine = container.read(canvasEngineProvider('c1').notifier);
      engine.document.setViewport(_viewport);
      await _settle();
      expect(engine.document.isFitted, isTrue);
      sub.close();
      await _settle();
      expect(container.read(canvasViewMemoryProvider).recall('c1'), isNull);
    },
  );

  test('a view the viewer moved is remembered', () async {
    boot(inCall: const [_ada]);
    final sub = container.listen(canvasEngineProvider('c1'), (_, _) {});
    final engine = container.read(canvasEngineProvider('c1').notifier);
    engine.document.setViewport(_viewport);
    await _settle();
    engine.document.setCamera(
      engine.document.camera.copyWith(zoom: engine.document.camera.zoom * 2),
    );
    sub.close();
    await _settle();
    expect(container.read(canvasViewMemoryProvider).recall('c1'), isNotNull);
  });

  test('the opening view settles on what loaded', () async {
    boot();
    final engine = await open();
    expect(engine.document.openingView!.center.dx, greaterThan(1500));
  });

  test(
    'the opening view settles on what loaded when paging gives up',
    () async {
      boot(failPaging: true);
      final engine = await open();
      expect(engine.document.openingView!.center.dx, greaterThan(1500));
    },
  );

  test('a viewer who started drawing is not reframed by the load', () async {
    boot();
    final engine = await open(touch: true);
    expect(engine.document.openingView!.center.dx, lessThan(1500));
  });

  test('a second settle after more content loaded leaves the view alone', () {
    boot();
    final document = CanvasDocument()..setViewport(_viewport);
    addTearDown(document.dispose);
    final opening = CanvasOpeningView(
      ref: container.read(_ref),
      document: document,
      channelId: 'c1',
    )..open();
    opening.settle();
    final settled = document.camera;
    document
      ..applyPlaced(
        const CanvasStrokeInput(
          id: 'far',
          seq: 5,
          zIndex: 5,
          x: -800,
          y: -400,
          w: 100,
          h: 100,
          points: [],
          width: 0,
          colorKey: 'note',
          kind: CanvasObjectKind.note,
          text: 'far',
        ),
      )
      ..refresh();
    opening.settle();
    expect(document.camera, settled);
  });
}
