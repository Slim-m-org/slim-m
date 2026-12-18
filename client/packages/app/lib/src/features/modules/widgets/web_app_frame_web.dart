// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The iframe of decision 0149: scripts and the pointer lock, and an opaque origin.
library;

import 'dart:js_interop';
import 'dart:ui_web' as ui_web;

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

import '../providers/web_app_url.dart' show webAppLeaveMessage;

int _nextId = 0;

class WebAppFrame extends StatefulWidget {
  const WebAppFrame({
    super.key,
    required this.url,
    this.onLoaded,
    this.onNavigated,
    this.onLeave,
    this.blocked = false,
  });

  final String url;
  final VoidCallback? onLoaded;

  /// The frame loaded a second time, so the page took itself somewhere else.
  final VoidCallback? onNavigated;

  /// The page asked to be closed, with its own leave button.
  final VoidCallback? onLeave;

  /// Something in the app chrome is over the page: no pointer, no keyboard.
  final bool blocked;

  @override
  State<WebAppFrame> createState() => _WebAppFrameState();
}

class _WebAppFrameState extends State<WebAppFrame> {
  late final String _viewType = 'slimm-web-app-${++_nextId}';
  final web.HTMLIFrameElement _frame = web.HTMLIFrameElement();
  int _loads = 0;
  late final JSFunction _onMessage = _message.toJS;

  /// The page's origin is opaque, so the sender is told by its window.
  void _message(web.MessageEvent event) {
    if (event.source != _frame.contentWindow) return;
    if (event.data.dartify() == webAppLeaveMessage) widget.onLeave?.call();
  }

  @override
  void initState() {
    super.initState();
    _frame
      ..setAttribute('sandbox', 'allow-scripts allow-pointer-lock')
      ..allow = 'fullscreen; pointer-lock'
      ..allowFullscreen = true
      ..src = widget.url;
    _frame.style
      ..setProperty('border', 'none')
      ..setProperty('width', '100%')
      ..setProperty('height', '100%');
    _frame.addEventListener(
      'load',
      (web.Event _) {
        if (++_loads > 1) {
          _frame.src = 'about:blank';
          widget.onNavigated?.call();
          return;
        }
        widget.onLoaded?.call();
        if (!widget.blocked) _frame.focus();
      }.toJS,
    );
    web.window.addEventListener('message', _onMessage);
    ui_web.platformViewRegistry.registerViewFactory(
      _viewType,
      (int _) => _frame,
    );
  }

  @override
  void didUpdateWidget(WebAppFrame old) {
    super.didUpdateWidget(old);
    if (old.blocked == widget.blocked) return;
    _frame.style.setProperty(
      'pointer-events',
      widget.blocked ? 'none' : 'auto',
    );
    if (widget.blocked) {
      _frame.setAttribute('inert', '');
      _frame.blur();
    } else {
      _frame.removeAttribute('inert');
      _frame.focus();
    }
  }

  @override
  void dispose() {
    web.window.removeEventListener('message', _onMessage);
    _frame.src = 'about:blank';
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => HtmlElementView(viewType: _viewType);
}
