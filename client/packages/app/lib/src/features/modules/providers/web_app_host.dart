// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The desktop runners' web app view (decision 0149): a real child view over
/// the page's rectangle, so it has the keyboard, the mouse lock and the GPU.
/// The native halves are `linux/runner/web_app_channel.cc` and the Windows
/// runner's; the channel and its calls are fixed by the decision record.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_platform/platform.dart' show isDesktopHost;

/// What the native view reports back about its page.
enum WebAppEvent { loaded, failed, crashed }

/// The one native web app view of the process.
abstract interface class WebAppHost {
  /// Whether this build and machine can show the view at all.
  Future<bool> probe();

  /// Loads [url], the only address the view will ever show; false if refused.
  Future<bool> open(String url);

  /// Puts the view over [rect], in logical window pixels.
  Future<void> bounds(Rect rect, double pixelRatio);

  /// Shows or hides the view without closing it.
  Future<void> visible(bool on);

  /// Gives the view the keyboard.
  Future<void> focus();

  /// Destroys the view and hands the keyboard back to Flutter.
  Future<void> close();

  Stream<WebAppEvent> get events;
}

/// The method channel of decision 0149.
class NativeWebAppHost implements WebAppHost {
  NativeWebAppHost([MethodChannel? channel])
    : _channel = channel ?? const MethodChannel(channelName) {
    _channel.setMethodCallHandler(_fromNative);
  }

  static const channelName = 'top.npcserver.slimm/web_app';

  final MethodChannel _channel;
  final _events = StreamController<WebAppEvent>.broadcast();

  @override
  Stream<WebAppEvent> get events => _events.stream;

  Future<Object?> _fromNative(MethodCall call) async {
    if (call.method != 'event') return null;
    final args = call.arguments;
    final name = args is Map ? args['event'] : args;
    for (final event in WebAppEvent.values) {
      if (event.name == name) _events.add(event);
    }
    return null;
  }

  Future<T?> _call<T>(String method, [Object? args]) async {
    try {
      return await _channel.invokeMethod<T>(method, args);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<bool> probe() async => await _call<bool>('probe') ?? false;

  @override
  Future<bool> open(String url) async =>
      await _call<bool>('open', {'url': url}) ?? false;

  @override
  Future<void> bounds(Rect rect, double pixelRatio) => _call<void>('bounds', {
    'x': rect.left,
    'y': rect.top,
    'width': rect.width,
    'height': rect.height,
    'pixelRatio': pixelRatio,
  });

  @override
  Future<void> visible(bool on) => _call<void>('visible', {'on': on});

  @override
  Future<void> focus() => _call<void>('focus');

  @override
  Future<void> close() => _call<void>('close');
}

/// The native host on a desktop build, null on the web and on phones, which open the browser.
final webAppHostProvider = Provider<WebAppHost?>(
  (ref) => !kIsWeb && isDesktopHost ? NativeWebAppHost() : null,
);
