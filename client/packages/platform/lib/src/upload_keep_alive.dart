// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keeps the process running while attachments upload, so minimizing the app
/// does not cut them off.
///
/// Android runs a foreground service whose notification shows the progress.
/// iOS holds a background task, which the system ends after about thirty
/// seconds; an upload it cut resumes from the server's offset on return.
/// Everywhere else the process already runs, so this does nothing.
library;

import 'package:flutter/services.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import 'host_platform.dart';

const _channelName = 'top.npcserver.slimm/upload_keep_alive';

/// Starts an iOS background task; null when refused, and [onExpired] runs if the system ends it first.
typedef BeginIosTask = Future<int?> Function({void Function()? onExpired});

/// Starts and ends the system's hold on the process; never throws.
class UploadKeepAlive {
  /// [beginIosTask] and [endIosTask] are the iOS background task, passed in so
  /// this package keeps one channel per native feature.
  UploadKeepAlive({
    MethodChannel? channel,
    bool? isAndroid,
    bool? isIOS,
    BeginIosTask? beginIosTask,
    Future<void> Function(int id)? endIosTask,
  })  : _channel = channel ?? const MethodChannel(_channelName),
        _isAndroid = isAndroid ?? isAndroidHost,
        _isIOS = isIOS ?? isIOSHost,
        _beginIosTask = beginIosTask,
        _endIosTask = endIosTask;

  final MethodChannel _channel;
  final bool _isAndroid;
  final bool _isIOS;
  final BeginIosTask? _beginIosTask;
  final Future<void> Function(int id)? _endIosTask;
  Future<int?>? _iosTask;

  /// Holds the process and shows [text]; [percent] is null while unknown.
  Future<void> show({required String text, int? percent}) async {
    if (_isAndroid) {
      await _invoke('show', {'text': text, 'percent': percent ?? -1});
    } else if (_isIOS) {
      // The pending start is kept, so overlapping shows join one task and a hide waits for it.
      await (_iosTask ?? _holdIosTask());
    }
  }

  /// A task that was refused or has expired holds nothing, so it is forgotten and the next show asks again.
  Future<int?> _holdIosTask() {
    late final Future<int?> start;
    void forget() {
      if (identical(_iosTask, start)) _iosTask = null;
    }

    start = _startIosTask(forget).then((task) {
      if (task == null) forget();
      return task;
    });
    return _iosTask = start;
  }

  Future<int?> _startIosTask(void Function() onExpired) async {
    try {
      return await _beginIosTask?.call(onExpired: onExpired);
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.platform,
        'Could not start the iOS upload task',
        error,
        stack,
      );
      return null;
    }
  }

  /// Lets go of the process once nothing is uploading.
  Future<void> hide() async {
    if (_isAndroid) {
      await _invoke('hide', null);
      return;
    }
    final pending = _iosTask;
    _iosTask = null;
    if (!_isIOS || pending == null) return;
    final task = await pending;
    if (task != null) await _endIosTask?.call(task);
  }

  Future<void> _invoke(String method, Object? arguments) async {
    try {
      await _channel.invokeMethod<void>(method, arguments);
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.platform,
        'Could not $method the upload keep-alive',
        error,
        stack,
      );
    }
  }
}
