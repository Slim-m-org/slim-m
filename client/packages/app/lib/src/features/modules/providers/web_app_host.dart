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
enum WebAppEvent {
  loaded,
  failed,
  crashed,

  /// The page asked to be closed, with its own leave button.
  left,
}

/// The one native web app view of the process, owned by whoever opened it
/// last: a call from anyone else is ignored, so a page that is on its way out
/// cannot close or move the view of the page that replaced it.
abstract interface class WebAppHost {
  /// Whether this build and machine can show the view at all.
  Future<bool> probe();

  /// Makes [owner] the owner and loads [url], the only address the view will
  /// ever show; false if refused.
  Future<bool> open(Object owner, String url);

  /// Puts the view over [rect], in logical window pixels.
  Future<void> bounds(Object owner, Rect rect, double pixelRatio);

  /// Shows or hides the view without closing it.
  Future<void> visible(Object owner, bool on);

  /// Gives the view the keyboard.
  Future<void> focus(Object owner);

  /// Hands the keyboard back to Flutter without hiding the view.
  Future<void> release(Object owner);

  /// Destroys the view and hands the keyboard back to Flutter.
  Future<void> close(Object owner);

  Stream<WebAppEvent> get events;

  /// What the page posted to the app, as the JSON text it sent; empty where the view cannot hear a page.
  Stream<String> get messages;

  /// Posts [message], a JSON text, to the page as a `message` event on its window.
  Future<void> post(Object owner, String message);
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
  final _messages = StreamController<String>.broadcast();
  Object? _owner;

  @override
  Stream<WebAppEvent> get events => _events.stream;

  @override
  Stream<String> get messages => _messages.stream;

  Future<Object?> _fromNative(MethodCall call) async {
    if (call.method != 'event') return null;
    final args = call.arguments;
    final name = args is Map ? args['event'] : args;
    if (_owner == null) return null;
    if (name == 'message') {
      final text = args is Map ? args['data'] : null;
      if (text is String) _messages.add(text);
      return null;
    }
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
  Future<bool> open(Object owner, String url) async {
    _owner = owner;
    final opened = await _call<bool>('open', {'url': url}) ?? false;
    if (!opened && identical(_owner, owner)) _owner = null;
    return opened;
  }

  @override
  Future<void> bounds(Object owner, Rect rect, double pixelRatio) async {
    if (!identical(_owner, owner)) return;
    await _call<void>('bounds', {
      'x': rect.left,
      'y': rect.top,
      'width': rect.width,
      'height': rect.height,
      'pixelRatio': pixelRatio,
    });
  }

  @override
  Future<void> visible(Object owner, bool on) async {
    if (identical(_owner, owner)) await _call<void>('visible', {'on': on});
  }

  @override
  Future<void> focus(Object owner) async {
    if (identical(_owner, owner)) await _call<void>('focus');
  }

  @override
  Future<void> release(Object owner) async {
    if (identical(_owner, owner)) await _call<void>('release');
  }

  @override
  Future<void> post(Object owner, String message) async {
    if (identical(_owner, owner)) await _call<void>('post', {'data': message});
  }

  @override
  Future<void> close(Object owner) async {
    if (!identical(_owner, owner)) return;
    _owner = null;
    await _call<void>('close');
  }
}

/// The native host on a desktop build, null on the web and on phones, which open the browser.
final webAppHostProvider = Provider<WebAppHost?>(
  (ref) => !kIsWeb && isDesktopHost ? NativeWebAppHost() : null,
);
