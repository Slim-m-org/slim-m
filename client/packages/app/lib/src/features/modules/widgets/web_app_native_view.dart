// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The page's rectangle for the desktop runners' native web app view
/// (decision 0149). The view is not a Flutter widget, so this box only
/// reports where it lies, hides the view while a route, menu or dialog is
/// over it, and closes it with the page.
library;

import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/chrome_cover.dart';
import '../../../providers/overlay_cover.dart';
import '../providers/web_app_host.dart';

class WebAppNativeView extends ConsumerStatefulWidget {
  const WebAppNativeView({
    super.key,
    required this.host,
    required this.url,
    required this.onEvent,
    required this.onRefused,
  });

  final WebAppHost host;

  /// Shown once and never navigated away from; holds the ticket, so never printed.
  final String url;
  final ValueChanged<WebAppEvent> onEvent;

  /// The native side declined to open [url], and the page is not on screen.
  final VoidCallback onRefused;

  @override
  ConsumerState<WebAppNativeView> createState() => _WebAppNativeViewState();
}

class _WebAppNativeViewState extends ConsumerState<WebAppNativeView> {
  StreamSubscription<WebAppEvent>? _events;
  bool _open = false;
  bool _shown = false;
  bool _sendQueued = false;
  Rect? _rect;
  double _ratio = 1;
  (Rect, double)? _sentBounds;
  bool? _sentVisible;

  @override
  void initState() {
    super.initState();
    _events = widget.host.events.listen(widget.onEvent);
    unawaited(_openView());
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
    if (_sentBounds != (rect, _ratio)) {
      _sentBounds = (rect, _ratio);
      await host.bounds(this, rect, _ratio);
    }
    if (!mounted || _sentVisible == _shown) return;
    final wasHidden = _sentVisible != true;
    _sentVisible = _shown;
    await host.visible(this, _shown);
    if (_shown && wasHidden && mounted) await host.focus(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ratio = View.of(context).devicePixelRatio;
    if (ratio != _ratio) {
      _ratio = ratio;
      _queueSend();
    }
  }

  @override
  void dispose() {
    unawaited(_events?.cancel());
    unawaited(widget.host.close(this));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final route = ModalRoute.of(context);
    final covered = ref.watch(
      overlayCoverProvider.select((stack) => stack.covers(route)),
    );
    final chrome = ref.watch(appChromeCoversPageProvider);
    final shown = (route?.isCurrent ?? true) && !covered && !chrome;
    if (shown != _shown) {
      _shown = shown;
      _queueSend();
    }
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (_) => unawaited(widget.host.focus(this)),
      child: _RectProbe(
        onPainted: _onPainted,
        viewRatio: View.of(context).devicePixelRatio,
        child: const SizedBox.expand(),
      ),
    );
  }
}

/// Reports its own rectangle in logical window pixels, through every scale
/// transform above it, every time it is painted,
/// which follows every layout change, window resize and scale change.
class _RectProbe extends SingleChildRenderObjectWidget {
  const _RectProbe({
    required this.onPainted,
    required this.viewRatio,
    super.child,
  });

  final ValueChanged<Rect> onPainted;

  /// The window's own pixel ratio, which a UI scale does not change.
  final double viewRatio;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderRectProbe(onPainted, viewRatio);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderRectProbe renderObject,
  ) => renderObject.onPainted = onPainted;
}

class _RenderRectProbe extends RenderProxyBox {
  _RenderRectProbe(this.onPainted, this.viewRatio);

  ValueChanged<Rect> onPainted;
  double viewRatio;

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    final device = MatrixUtils.transformRect(
      getTransformTo(null),
      Offset.zero & size,
    );
    onPainted(
      Rect.fromLTRB(
        device.left / viewRatio,
        device.top / viewRatio,
        device.right / viewRatio,
        device.bottom / viewRatio,
      ),
    );
  }
}
