// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The page's rectangle for the desktop runners' native web app view
/// (decision 0149). The view is not a Flutter widget, so this box only
/// reports where it lies, hides the view while a route, menu or dialog is
/// over it, and closes it with the page.
library;

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/app_lifecycle.dart';
import '../../../providers/chrome_cover.dart';
import '../providers/running_game.dart';
import '../providers/web_app_host.dart';
import '../providers/web_app_picture.dart';

class WebAppNativeView extends ConsumerStatefulWidget {
  const WebAppNativeView({
    super.key,
    required this.host,
    required this.url,
    required this.onEvent,
    required this.onRefused,
    this.onPageMessage,
    this.hidden = false,
    this.takesKeyboard = true,
  });

  final WebAppHost host;

  /// Shown once and never navigated away from; holds the ticket, so never printed.
  final String url;
  final ValueChanged<WebAppEvent> onEvent;

  /// The native side declined to open [url], and the page is not on screen.
  final VoidCallback onRefused;

  /// What the page posted, already decoded; the reply goes back to the page.
  final PageMessageHandler? onPageMessage;

  /// Kept open but not shown, as in the slim bar.
  final bool hidden;

  /// Whether showing the view gives it the keyboard; a small window must not take it from a text field.
  final bool takesKeyboard;

  @override
  ConsumerState<WebAppNativeView> createState() => _WebAppNativeViewState();
}

class _WebAppNativeViewState extends ConsumerState<WebAppNativeView>
    with WidgetsBindingObserver {
  StreamSubscription<WebAppEvent>? _events;
  StreamSubscription<String>? _messages;
  bool _open = false;
  bool _shown = false;
  bool _sendQueued = false;
  Rect? _rect;
  (Rect, double)? _sentBounds;
  bool? _sentVisible;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _events = widget.host.events.listen(widget.onEvent);
    _messages = widget.host.messages.listen(
      (text) => unawaited(_pageMessage(text)),
    );
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    unawaited(_openView());
  }

  /// A press anywhere else in the app is for Flutter, so the keyboard goes back to it.
  void _onPointer(PointerEvent event) {
    final rect = _rect;
    if (event is! PointerDownEvent || widget.takesKeyboard || !_open) return;
    // A press in another window of the app, a call pop-out, is not for this one.
    if (!mounted || event.viewId != View.of(context).viewId) return;
    if (rect != null && !rect.contains(event.position)) {
      unawaited(widget.host.release(this));
    }
  }

  Future<void> _pageMessage(String text) async {
    final handler = widget.onPageMessage;
    if (handler == null) return;
    await handler(decodePageMessage(text), (answer) {
      if (mounted) unawaited(widget.host.post(this, pageAnswerJson(answer)));
    });
  }

  Future<void> _openView() async {
    final accepted = await widget.host.open(this, widget.url);
    if (!mounted) return;
    if (!accepted) {
      widget.onRefused();
      return;
    }
    _open = true;
    _queueSend();
  }

  void _onPainted(Rect rect) {
    if (rect == _rect) return;
    _rect = rect;
    _queueSend();
  }

  /// After the frame, so a rectangle read during paint is sent once it is settled.
  void _queueSend() {
    if (_sendQueued) return;
    _sendQueued = true;
    SchedulerBinding.instance
      ..addPostFrameCallback((_) {
        _sendQueued = false;
        unawaited(_send());
      })
      ..ensureVisualUpdate();
  }

  Future<void> _send() async {
    final rect = _rect;
    if (!mounted || !_open || rect == null || rect.isEmpty) return;
    final host = widget.host;
    final bounds = (rect, View.of(context).devicePixelRatio);
    if (_sentBounds != bounds) {
      _sentBounds = bounds;
      await host.bounds(this, rect, bounds.$2);
    }
    if (!mounted) return;
    final shown = _shown && ref.read(appVisibleProvider);
    if (_sentVisible == shown) return;
    final wasHidden = _sentVisible != true;
    _sentVisible = shown;
    await host.visible(this, shown);
    if (shown && wasHidden && mounted && widget.takesKeyboard) {
      await host.focus(this);
    }
  }

  @override
  void didUpdateWidget(WebAppNativeView old) {
    super.didUpdateWidget(old);
    // Made big while shown: it was left unfocused as a window, and now it is the page.
    if (widget.takesKeyboard && !old.takesKeyboard && _sentVisible == true) {
      unawaited(widget.host.focus(this));
    }
  }

  /// The display scale can change with the page open, and `View.of` tells nobody.
  @override
  void didChangeMetrics() => _queueSend();

  @override
  void dispose() {
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_events?.cancel());
    unawaited(_messages?.cancel());
    unawaited(widget.host.close(this));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final route = ModalRoute.of(context);
    final covered = ref.watch(gameCoveredProvider);
    final chrome = ref.watch(appChromeCoversPageProvider);
    // Told at once, as a hidden window draws no frame: the page then stops drawing and hands on a match it runs.
    ref.listen(appVisibleProvider, (_, _) => unawaited(_send()));
    final shown =
        (route?.isCurrent ?? true) && !covered && !chrome && !widget.hidden;
    if (shown != _shown) {
      _shown = shown;
      _queueSend();
    }
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (_) => unawaited(widget.host.focus(this)),
      child: _RectProbe(onPainted: _onPainted, child: const SizedBox.expand()),
    );
  }
}

/// Reports its own rectangle in logical window pixels, through every scale
/// transform above it, every time it is painted,
/// which follows every layout change, window resize and scale change.
class _RectProbe extends SingleChildRenderObjectWidget {
  const _RectProbe({required this.onPainted, super.child});

  final ValueChanged<Rect> onPainted;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderRectProbe(onPainted);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderRectProbe renderObject,
  ) => renderObject.onPainted = onPainted;
}

class _RenderRectProbe extends RenderProxyBox {
  _RenderRectProbe(this.onPainted);

  ValueChanged<Rect> onPainted;

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    onPainted(
      MatrixUtils.transformRect(getTransformTo(null), Offset.zero & size),
    );
  }
}
