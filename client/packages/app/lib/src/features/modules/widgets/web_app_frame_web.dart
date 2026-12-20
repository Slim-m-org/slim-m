// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The iframe of decision 0149: scripts and the pointer lock, and an opaque origin.
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:ui_web' as ui_web;

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

import '../providers/web_app_picture.dart';
import '../providers/web_app_url.dart' show webAppLeaveMessage;

int _nextId = 0;

class WebAppFrame extends StatefulWidget {
  const WebAppFrame({
    super.key,
    required this.url,
    this.onLoaded,
    this.onNavigated,
    this.onLeave,
    this.onPageMessage,
    this.blocked = false,
    this.covered = false,
    this.hidden = false,
    this.takesKeyboard = true,
  });

  final String url;
  final VoidCallback? onLoaded;

  /// The frame loaded a second time, so the page took itself somewhere else.
  final VoidCallback? onNavigated;

  /// The page asked to be closed, with its own leave button.
  final VoidCallback? onLeave;

  /// What the page posted to its parent; the reply goes back to the page.
  final PageMessageHandler? onPageMessage;

  /// Something in the app chrome is over the page: no pointer, no keyboard.
  final bool blocked;

  /// A sheet or dialog is above the page: it is not drawn, and still loaded.
  final bool covered;

  /// Not shown at all, as in the slim bar; the page is told it is hidden.
  final bool hidden;

  /// Whether the frame takes the keyboard when it loads or its cover lifts; a small window must not.
  final bool takesKeyboard;

  @override
  State<WebAppFrame> createState() => _WebAppFrameState();
}

class _WebAppFrameState extends State<WebAppFrame> {
  late final String _viewType = 'slimm-web-app-${++_nextId}';
  final web.HTMLIFrameElement _frame = web.HTMLIFrameElement();
  int _loads = 0;
  bool _told = true;
  bool _loaded = false;
  late final JSFunction _onMessage = _message.toJS;

  /// The page's origin is opaque, so the sender is told by its window.
  void _message(web.MessageEvent event) {
    final source = _frame.contentWindow;
    // Identity, not ==: dart2js reads a property off the window for ==, which a cross-origin window refuses.
    if (source == null || !identical(event.source, source)) return;
    final data = event.data.dartify();
    if (data == webAppLeaveMessage) {
      widget.onLeave?.call();
    } else if (data is Map) {
      unawaited(widget.onPageMessage?.call(data, (a) => _reply(source, a)));
    }
  }

  void _reply(web.Window page, PictureAnswer answer) {
    if (!mounted) return;
    // The page's origin is opaque, so only a wildcard target reaches it.
    page.postMessage(
      {'type': webAppSavedMessage, 'result': answer.name}.jsify(),
      '*'.toJS,
    );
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
    _showAs();
    _frame.addEventListener(
      'load',
      (web.Event _) {
        if (++_loads > 1) {
          _frame.src = 'about:blank';
          widget.onNavigated?.call();
          return;
        }
        _loaded = true;
        _tellVisible();
        widget.onLoaded?.call();
        if (!widget.blocked && widget.takesKeyboard) _frame.focus();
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
    _showAs();
    _tellVisible();
    _takeKeyboardWhenMadeBig(old);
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
      if (widget.takesKeyboard) _frame.focus();
    }
  }

  void _takeKeyboardWhenMadeBig(WebAppFrame old) {
    if (widget.takesKeyboard && !old.takesKeyboard && !widget.blocked) {
      _frame.focus();
    }
  }

  /// The page hears each change, as its own document never says it was hidden.
  void _tellVisible() {
    final visible = !widget.hidden && !widget.covered;
    final page = _frame.contentWindow;
    // Nothing is heard before the page's own load, so a page that starts hidden is told once it is up.
    if (!_loaded || visible == _told || page == null) return;
    _told = visible;
    page.postMessage(
      {'type': webAppVisibleMessage, 'visible': visible}.jsify(),
      '*'.toJS,
    );
  }

  /// Hidden by style and never by leaving the tree: a frame put back in the page loads again.
  void _showAs() {
    _frame.style
      ..setProperty('display', widget.hidden ? 'none' : 'block')
      ..setProperty('visibility', widget.covered ? 'hidden' : 'visible');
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
