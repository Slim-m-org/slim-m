// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A [CanvasCallDock] wrapped for a widget test: a real [VoiceController]
/// over a hand-driven [FakeSession] (so the call section's mic/camera/leave
/// buttons reach something real), and the same
/// `support/canvas_tools_row_fixtures.dart` fill-in-the-blanks shape for the
/// canvas section, reused rather than duplicated.
library;

import 'package:slimm_app/src/features/canvas/providers/canvas_edge_style.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/bot_ui_uses.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_app/src/features/voice/providers/voice_health.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_call_dock.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_header_actions.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_tool_card.dart';
import 'package:slimm_app/src/features/canvas/providers/canvas_pen_style.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../features/voice/voice_controller_harness.dart';
import 'quiet_first_call_hints.dart';
import 'canvas_tools_row_fixtures.dart';

/// A connected [VoiceFlags] with sensible defaults, matching what
/// `callDockDataFor` would hand this dock for an ordinary active call.
const connectedVoiceState = VoiceFlags(state: VoiceSessionState.connected);

/// Pumps a [CanvasCallDock]. When [withCall] is true, the dock's call
/// section is wired to a real [VoiceController] over a [FakeSession] built
/// and owned by this function - the same "one container, read its own
/// controller back out" shape `voice_call_controls_test.dart`'s own
/// `pumpControls` already uses, so a tap really lands on the controller (and
/// session) this function returns rather than on an unrelated ambient one.
Future<
  ({
    ProviderContainer container,
    VoiceController? controller,
    FakeSession? session,
  })
>
pumpCanvasCallDock(
  WidgetTester tester, {
  bool withCall = false,
  VoiceFlags callVoice = connectedVoiceState,
  CanvasDockData? canvas,
  double width = 800,
  bool? touch,
  bool hug = false,
  bool compact = false,
  Brightness brightness = Brightness.dark,
  Key? boundaryKey,
  List<api.ChannelBotUi> bots = const [],
  bool canFlipCamera = false,
  List<VoiceParticipant>? participants,
  Set<String> poorConnections = const {},
  List<Override> overrides = const [],
  bool firstCallHints = false,
}) async {
  await quietFirstCallHintsKeepingPrefs(firstCallHints);
  final session = withCall ? FakeSession(canFlipCamera: canFlipCamera) : null;
  final container = ProviderContainer(
    overrides: [
      canvasEdgesSupportedProvider.overrideWithValue(false),
      canvasFramesSupportedProvider.overrideWithValue(false),
      ...overrides,
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      channelBotUiProvider.overrideWith((ref, _) async => bots),
      if (poorConnections.isNotEmpty)
        poorConnectionsProvider.overrideWith(
          (ref) => ListenableState(ValueNotifier(poorConnections)),
        ),
      if (participants != null)
        voiceParticipantsProvider.overrideWithValue(participants),
      if (session != null)
        voiceControllerProvider.overrideWith(
          (ref) => VoiceController(ref, session: session),
        ),
    ],
  );
  addTearDown(container.dispose);
  // Held open: autoDispose would otherwise leave a disposal timer behind when a test re-pumps.
  container.listen(channelBotUiProvider('c1'), (_, _) {});
  final controller = withCall
      ? container.read(voiceControllerProvider.notifier)
      : null;
  final dock = CanvasCallDock(
    call: controller == null
        ? null
        : CallDockData(
            voice: callVoice,
            controller: controller,
            channelId: 'c1',
          ),
    canvas: canvas,
    compact: compact,
  );
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: RepaintBoundary(
        key: boundaryKey,
        child: MaterialApp(
          theme: buildTheme(
            brightness,
            brightness == Brightness.dark ? AppTokens.dark : AppTokens.light,
          ),
          home: Scaffold(
            body: _withTouch(
              touch,
              Stack(
                children: [
                  // The tool card (above phone width) and the header's actions are not in the dock; mounted where the pane puts them.
                  if (!compact && canvas != null)
                    Positioned.fill(
                      child: CanvasToolCardOverlay(canvas: canvas),
                    ),
                  if (canvas != null && !canvas.fullscreen)
                    Align(
                      alignment: Alignment.topRight,
                      child: CanvasHeaderEditGroup(canvas: canvas),
                    ),
                  // Bottom-aligned: see `canvas_tools_row_fixtures.dart`'s own doc for why this dock needs to sit there.
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: ConstrainedBox(
                      constraints: hug
                          ? BoxConstraints(maxWidth: width)
                          : BoxConstraints.tightFor(width: width),
                      child: dock,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return (container: container, controller: controller, session: session);
}

// A bare SizedBox does not force touch density; see `canvas_tools_row_fixtures.dart`.
Widget _withTouch(bool? touch, Widget child) =>
    touch == null ? child : AppTouchTargets(enabled: touch, child: child);

/// A [CanvasDockData] with every callback filled in with a no-op, exactly
/// `buildCanvasToolsRow`'s own defaults, plus a real [VoiceState] and the
/// controller the call side needs already wired.
CanvasDockData buildCanvasDockData({
  VoidCallback? onClose,
  bool activityLogOpen = false,
  VoidCallback? onUndo,
  bool canUndo = false,
  ValueChanged<CanvasTool>? onToolChanged,
  CanvasTool tool = CanvasTool.pen,
  CanvasPenStyle pen = const CanvasPenStyle(),
  ValueChanged<CanvasPenStyle>? onPenChanged,
  CanvasShapeKind shapeKind = CanvasShapeKind.rectangle,
  ValueChanged<CanvasShapeKind>? onShapeKindChanged,
  bool fullscreen = false,
  VoidCallback? onToggleFullscreen,
  bool toolsHidden = false,
  VoidCallback? onToggleToolsHidden,
}) {
  final row = buildCanvasToolsRow(
    activityLogOpen: activityLogOpen,
    onUndo: onUndo,
    canUndo: canUndo,
    onToolChanged: onToolChanged,
    tool: tool,
    pen: pen,
    onPenChanged: onPenChanged,
    shapeKind: shapeKind,
    onShapeKindChanged: onShapeKindChanged,
  );
  return CanvasDockData(
    tool: row.tool,
    onToolChanged: row.onToolChanged,
    canDraw: row.canDraw,
    canUndo: row.canUndo,
    onUndo: row.onUndo,
    canRedo: row.canRedo,
    onRedo: row.onRedo,
    canManage: row.canManage,
    onClear: row.onClear,
    selection: row.selection,
    onBringToFront: row.onBringToFront,
    onSendToBack: row.onSendToBack,
    onDeleteSelected: row.onDeleteSelected,
    activityLogOpen: row.activityLogOpen,
    onToggleActivityLog: row.onToggleActivityLog,
    shapeKind: row.shapeKind,
    onShapeKindChanged: row.onShapeKindChanged,
    pen: row.pen,
    onPenChanged: row.onPenChanged,
    onClose: onClose ?? () {},
    hasSelfBubble: row.hasSelfBubble,
    selfBubbleHidden: row.selfBubbleHidden,
    onToggleSelfBubbleHidden: row.onToggleSelfBubbleHidden,
    hiddenTiles: row.hiddenTiles,
    onShowTile: row.onShowTile,
    fullscreen: fullscreen,
    onToggleFullscreen: onToggleFullscreen ?? () {},
    toolsHidden: toolsHidden,
    onToggleToolsHidden: onToggleToolsHidden,
  );
}
