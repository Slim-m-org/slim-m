// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The iframe of decision 0149: scripts and the pointer lock, and an opaque origin.
library;

import 'dart:js_interop';
import 'dart:ui_web' as ui_web;

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

int _nextId = 0;

class WebAppFrame extends StatefulWidget {
  const WebAppFrame({super.key, required this.url, this.onLoaded});

  final String url;
  final VoidCallback? onLoaded;

  @override
  State<WebAppFrame> createState() => _WebAppFrameState();
}

class _WebAppFrameState extends State<WebAppFrame> {
  late final String _viewType = 'slimm-web-app-${++_nextId}';
  final web.HTMLIFrameElement _frame = web.HTMLIFrameElement();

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
        widget.onLoaded?.call();
        _frame.focus();
      }.toJS,
    );
    ui_web.platformViewRegistry.registerViewFactory(
      _viewType,
      (int _) => _frame,
    );
  }

  @override
  void dispose() {
    _frame.src = 'about:blank';
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => HtmlElementView(viewType: _viewType);
}
