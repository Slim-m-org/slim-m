// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A viewer's pen over someone else's shared screen tile.
///
/// Offered only while that sharer allows it (`ScreenAnnotationFeed`). Marks
/// are ephemeral: they go to the sharer, whose overlay shows them on their
/// real screen, and fade here a few seconds later. Nothing is stored. A
/// picture file dropped on a screen that takes stamps is stamped where it lands.
library;

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart' show CanvasTool;

import '../../../providers/sync_controller.dart';
import '../../../widgets/app_drop_zone.dart';
import '../../screen_overlay/providers/screen_annotation_board.dart';
import '../../screen_overlay/providers/screen_annotation_feed.dart';
import '../../screen_overlay/providers/screen_annotation_mapping.dart';
import '../../screen_overlay/providers/screen_annotation_sender.dart';
import '../../screen_overlay/providers/stamp_images.dart';
import '../../voice/providers/share_zoom_controller.dart';
import '../../voice/providers/voice_flags.dart';
import '../../voice/widgets/share_zoom_view.dart';
import '../providers/armed_stamp.dart';
import '../providers/screen_annotate_tool.dart';
import 'armed_pen.dart';
import 'screen_annotate_painter.dart';
import 'screen_annotate_surface.dart';
import 'screen_annotate_toolbar.dart';
import 'screen_stamp_marks.dart';
import 'screen_stamp_placer.dart';
import 'screen_stamp_tools.dart';

/// The narrowest tile, in logical pixels, that gets the toolbar.
const screenAnnotateMinTileWidth = 220.0;

class ScreenAnnotateLayer extends ConsumerStatefulWidget {
  const ScreenAnnotateLayer({
    super.key,
    required this.sharerId,
    required this.sharerName,
    required this.tileRect,
    this.zoom,
    this.readOnly = false,
    this.fallbackAspect,
    this.canvasTool,
    this.shareToolState = false,
    this.toolbar = true,
    this.toolbarBottom = AppSpacing.s8,
  });

  final String sharerId;
  final String sharerName;

  /// The tile's rectangle in the board's screen coordinates.
  final Rect tileRect;

  /// The tile's zoom, so marks follow the video and not the viewport; null where it cannot zoom.
  final ShareZoomController? zoom;

  /// Shows the marks without a toolbar or consent, as on the sharer's own preview of their share.
  final bool readOnly;

  /// The shared screen's shape when no consent frame says it, as on the sharer's own preview.
  final double? fallbackAspect;

  /// The board's own tool on the canvas, which draws on the screen in place of the tile's toolbar.
  final CanvasTool? canvasTool;

  /// Keeps the picked tool for the whole call, so every share's layer starts with it; only the hovered or touched one draws.
  final bool shareToolState;

  /// Off where a dock over the tile holds the tools in its own card.
  final bool toolbar;

  /// Raised over whatever the tile writes along its lower edge.
  final double toolbarBottom;

  @override
  ConsumerState<ScreenAnnotateLayer> createState() =>
      _ScreenAnnotateLayerState();
}

class _ScreenAnnotateLayerState extends ConsumerState<ScreenAnnotateLayer>
    with SingleTickerProviderStateMixin {
  late final ScreenAnnotationFeed _feed = ref.read(
    screenAnnotationFeedProvider,
  );
  late final Ticker _ticker = createTicker(_onFrame);
  final _frame = ValueNotifier<int>(0);
  final _noteText = TextEditingController();
  ScreenAnnotateTool? _localTool;
  ScreenAnnotationSender? _sender;
  Offset? _shapeStart;
  bool _drawing = false;
  bool _leftWhileDrawing = false;
  Offset? _pendingNote;
  double? _aspect;

  /// Why the last stamp was refused, shown on the tile until it times out.
  String? _refusal;

  ScreenAnnotateTool? get _tool =>
      widget.shareToolState ? ref.read(screenAnnotateToolProvider) : _localTool;

  bool get _engaged =>
      !widget.shareToolState ||
      widget.canvasTool != null ||
      ref.read(screenAnnotateEngagedProvider) == widget.sharerId;

  void _engage() {
    if (!widget.shareToolState) return;
    ref.read(screenAnnotateEngagedProvider.notifier).state = widget.sharerId;
  }

  void _release() {
    if (!widget.shareToolState) return;
    // A stroke keeps the screen it started on, though the mouse crosses the bar over it.
    if (_drawing) {
      _leftWhileDrawing = true;
      return;
    }
    final engaged = ref.read(screenAnnotateEngagedProvider.notifier);
    if (engaged.state == widget.sharerId) engaged.state = null;
  }

  set _tool(ScreenAnnotateTool? tool) {
    if (!widget.shareToolState) {
      _localTool = tool;
      return;
    }
    ref.read(screenAnnotateToolProvider.notifier).state = tool;
  }

  @override
  void initState() {
    super.initState();
    if (widget.shareToolState) {
      ref.listenManual(screenAnnotateToolProvider, (_, _) {
        if (!mounted) return;
        _sender?.dispose();
        _sender = null;
        _shapeStart = null;
        setState(_dropPendingNote);
      });
      ref.listenManual(screenAnnotateEngagedProvider, (_, _) {
        if (mounted) setState(() {});
      });
    }
    _feed.addListener(_onFeed);
    widget.zoom?.addListener(_onFeed);
    _onFeed();
  }

  @override
  void didUpdateWidget(ScreenAnnotateLayer old) {
    super.didUpdateWidget(old);
    if (old.canvasTool != widget.canvasTool) {
      _endOpenStroke();
      _dropPendingNote();
    }
    if (old.zoom == widget.zoom) return;
    old.zoom?.removeListener(_onFeed);
    widget.zoom?.addListener(_onFeed);
  }

  @override
  void dispose() {
    _feed.removeListener(_onFeed);
    widget.zoom?.removeListener(_onFeed);
    _ticker.dispose();
    _frame.dispose();
    _noteText.dispose();
    _endOpenStroke();
    super.dispose();
  }

  void _onFrame(Duration _) {
    _frame.value++;
    // Marks fade on the clock without a feed event, so the last one's expiry is seen here.
    if (_feed.marksFor(widget.sharerId).isEmpty) _onFeed();
  }

  void _onFeed() {
    if (!mounted) return;
    final live = _feed.marksFor(widget.sharerId).isNotEmpty;
    if (live && !_ticker.isActive) _ticker.start();
    if (!live && _ticker.isActive) _ticker.stop();
    setState(() {});
  }

  /// Every shape the board offers lands as a circle: the screen only knows strokes, circles and notes.
  ScreenAnnotateTool? get _active => switch (widget.canvasTool) {
    null => _tool,
    CanvasTool.pen => ScreenAnnotateTool.pen,
    CanvasTool.shape => ScreenAnnotateTool.ellipse,
    CanvasTool.note || CanvasTool.text => ScreenAnnotateTool.note,
    CanvasTool.stamp => ScreenAnnotateTool.stamp,
    CanvasTool.pan ||
    CanvasTool.eraser ||
    CanvasTool.connect ||
    CanvasTool.frame => null,
  };

  late final _stamps = ScreenStampTools(
    ref: ref,
    sharerId: widget.sharerId,
    feed: _feed,
    onRefusal: (message) {
      if (mounted) setState(() => _refusal = message);
    },
  );

  void _pressStamp(BuildContext anchor) {
    if (_tool == ScreenAnnotateTool.stamp) {
      _setTool(null);
    } else if (ref.read(armedStampProvider).content == null) {
      _chooseStamp(anchor);
    } else {
      _setTool(ScreenAnnotateTool.stamp);
    }
  }

  void _chooseStamp(BuildContext anchor) => _stamps.choose(
    anchor,
    onPicked: () {
      if (mounted && widget.canvasTool == null) {
        _setTool(ScreenAnnotateTool.stamp);
      }
    },
  );

  Rect _content() {
    final aspect = _aspect ?? widget.fallbackAspect;
    final fitted = aspect == null
        ? Offset.zero & widget.tileRect.size
        : fitContent(widget.tileRect.size, aspect);
    return widget.zoom?.apply(fitted, widget.tileRect.size) ?? fitted;
  }

  void _setTool(ScreenAnnotateTool? tool) {
    _sender?.dispose();
    _sender = null;
    _tool = tool;
    if (tool != null) _engage();
    setState(_dropPendingNote);
  }

  void _dropPendingNote() {
    _pendingNote = null;
    _noteText.clear();
  }

  /// Sent a turn later: this runs while the tree is being taken down, where nothing may rebuild.
  void _endOpenStroke() {
    final sender = _sender;
    _sender = null;
    _shapeStart = null;
    _drawing = false;
    _leftWhileDrawing = false;
    if (sender != null) scheduleMicrotask(sender.dispose);
  }

  ScreenAnnotationSender _newSender() {
    // Read now, since the frame that ends a stroke can be sent after this state is gone.
    final sync = ref.read(syncControllerProvider.notifier);
    final self = ref
        .read(voiceParticipantsProvider)
        .firstWhere((p) => p.isLocal)
        .identity;
    return ScreenAnnotationSender(
      channelId: ref.read(voiceFlagsProvider).channelId!,
      sharerId: widget.sharerId,
      selfId: self,
      colorKey: armedPen(ref).colorKey,
      emit: (frame) => _emit(sync, frame),
    );
  }

  void _emit(SyncController sync, api.CanvasScreenAnnotation frame) {
    _feed.applyLocal(frame);
    sync.notifyCanvasScreenAnnotation(
      frame.channelId,
      frame.targetUserId,
      frame.kind,
      annotationId: frame.annotationId,
      points: frame.points,
      color: frame.color,
      text: frame.text,
      ended: frame.ended,
    );
  }

  Offset _norm(Offset local) => toNormalised(local, _content());

  void _panStart(DragStartDetails d) {
    _drawing = true;
    final sender = _sender = _newSender();
    if (_active == ScreenAnnotateTool.pen) {
      sender.beginStroke(_norm(d.localPosition));
    } else if (_active == ScreenAnnotateTool.ellipse) {
      _shapeStart = _norm(d.localPosition);
    }
  }

  void _panUpdate(DragUpdateDetails d) {
    final now = _norm(d.localPosition);
    if (_active == ScreenAnnotateTool.pen) {
      _sender?.extendStroke(now);
    } else if (_shapeStart != null) {
      _sender?.dragShape(_shapeStart!, now);
    }
  }

  void _panEnd() {
    if (_active == ScreenAnnotateTool.pen) _sender?.endStroke();
    if (_active == ScreenAnnotateTool.ellipse) _sender?.endShape();
    _shapeStart = null;
    _drawing = false;
    if (_leftWhileDrawing) {
      _leftWhileDrawing = false;
      _release();
    }
  }

  void _submitNote() {
    final at = _pendingNote;
    if (at == null) return;
    (_sender = _newSender()).note(_norm(at), _noteText.text);
    _noteText.clear();
    setState(() => _pendingNote = null);
  }

  @override
  Widget build(BuildContext context) {
    final consent = widget.readOnly ? null : _feed.consentFor(widget.sharerId);
    if (consent?.aspect != null) _aspect = consent!.aspect;
    final marks = _feed.marksFor(widget.sharerId);
    // Still a Positioned: a loose child would shrink the all-positioned Stack this lives in.
    if (consent == null && marks.isEmpty) return const _Nothing();
    if (consent == null && _tool != null && !widget.shareToolState) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _setTool(null);
      });
    }
    final content = _content();
    final showToolbar =
        widget.toolbar &&
        consent != null &&
        widget.canvasTool == null &&
        widget.tileRect.width >= screenAnnotateMinTileWidth;
    final zoomed = widget.zoom?.zoomed ?? false;
    final stamps = _stamps.takes(consent);
    final armed = ref.watch(armedStampProvider).content;
    final stamping = _active == ScreenAnnotateTool.stamp;
    final engaged = _engaged;
    final cache = ref.read(stampImageCacheProvider);
    return Positioned.fromRect(
      rect: widget.tileRect,
      child: ClipRect(
        clipBehavior: zoomed ? Clip.hardEdge : Clip.none,
        child: AppDropZone(
          enabled: stamps,
          label: 'Drop a picture to stamp it',
          icon: AppIcons.stamp,
          onDrop: (items, at) =>
              unawaited(_stamps.drop(items, toNormalised(at, _content()))),
          child: MouseRegion(
            opaque: false,
            onEnter: (_) {
              _leftWhileDrawing = false;
              _engageWithTool();
            },
            onExit: (_) => _release(),
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: (_) => _engageWithTool(),
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  IgnorePointer(
                    child: CustomPaint(
                      size: Size.infinite,
                      painter: ScreenMarksPainter(
                        marks: () => _feed.marksFor(widget.sharerId),
                        content: content,
                        now: () => _feed.now,
                        repaint: _frame,
                      ),
                    ),
                  ),
                  IgnorePointer(
                    child: ValueListenableBuilder<int>(
                      valueListenable: _frame,
                      builder: (_, _, _) => Stack(
                        clipBehavior: Clip.none,
                        children: [
                          ..._notes(content),
                          ...screenStampMarks(
                            marks: _feed.marksFor(widget.sharerId),
                            content: content,
                            now: _feed.now,
                            aspectOf: cache.aspectOf,
                            reduceMotion: MediaQuery.disableAnimationsOf(
                              context,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (engaged && stamping && stamps && armed != null)
                    Positioned.fill(
                      child: Listener(
                        onPointerSignal: _wheel,
                        child: ScreenStampPlacer(
                          content: content,
                          armed: armed,
                          aspectOf: cache.aspectOf,
                          onPlace: _stamps.place,
                          onPaste: _stamps.paste,
                          onCancel: () => _setTool(null),
                        ),
                      ),
                    )
                  else if (engaged &&
                      _active != null &&
                      !stamping &&
                      consent != null)
                    Positioned.fill(
                      child: ScreenAnnotateSurface(
                        onStart: _panStart,
                        onUpdate: _panUpdate,
                        onEnd: _panEnd,
                        onGone: _endOpenStroke,
                        // A wheel still zooms while a pen is picked, since this sits above the video.
                        onSignal: _wheel,
                        onTapUp: _active == ScreenAnnotateTool.note
                            ? (d) =>
                                  setState(() => _pendingNote = d.localPosition)
                            : null,
                      ),
                    ),
                  if (_refusal case final refusal?)
                    ScreenStampRefusal(
                      message: refusal,
                      onDismiss: () => setState(() => _refusal = null),
                    ),
                  if (_pendingNote != null) _noteField(),
                  if (showToolbar)
                    Positioned(
                      bottom: widget.toolbarBottom,
                      left: 0,
                      right: 0,
                      child: Center(
                        child: ScreenAnnotateToolbar(
                          sharerName: widget.sharerName,
                          tool: _tool,
                          onChanged: _setTool,
                          onStamp: stamps ? _pressStamp : null,
                          onChooseStamp: _chooseStamp,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _engageWithTool() {
    if (_tool != null) _engage();
  }

  void _wheel(PointerSignalEvent event) {
    final zoom = widget.zoom;
    if (zoom == null) return;
    GestureBinding.instance.pointerSignalResolver.register(
      event,
      (e) => applyShareZoomSignal(zoom, e, widget.tileRect.size),
    );
  }

  List<Widget> _notes(Rect content) {
    final now = _feed.now;
    return [
      for (final mark in _feed.marksFor(widget.sharerId))
        if (mark.kind == ScreenAnnotationKind.note &&
            mark.points.length == 2 &&
            mark.text != null)
          Positioned(
            left: fromNormalised(
              Offset(mark.points[0], mark.points[1]),
              content,
            ).dx,
            top: fromNormalised(
              Offset(mark.points[0], mark.points[1]),
              content,
            ).dy,
            child: ScreenNoteChip(text: mark.text!, alpha: mark.alphaAt(now)),
          ),
    ];
  }

  Widget _noteField() {
    final at = _pendingNote!;
    const width = 200.0;
    final left = at.dx.clamp(
      0.0,
      (widget.tileRect.width - width).clamp(0.0, double.infinity),
    );
    return Positioned(
      left: left,
      top: at.dy,
      width: width,
      child: Focus(
        onKeyEvent: (_, event) {
          if (event.logicalKey != LogicalKeyboardKey.escape) {
            return KeyEventResult.ignored;
          }
          setState(_dropPendingNote);
          return KeyEventResult.handled;
        },
        child: AppInput(
          controller: _noteText,
          autofocus: true,
          maxLength: api.InputLimits.screenNote,
          placeholder: 'Say something',
          size: AppInputSize.sm,
          semanticLabel: "Note for ${widget.sharerName}'s screen",
          onSubmitted: (_) => _submitNote(),
        ),
      ),
    );
  }
}

class _Nothing extends StatelessWidget {
  const _Nothing();

  @override
  Widget build(BuildContext context) =>
      const Positioned(width: 0, height: 0, child: SizedBox.shrink());
}
