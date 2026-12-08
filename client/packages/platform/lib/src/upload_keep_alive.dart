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

/// Starts and ends the system's hold on the process; never throws.
class UploadKeepAlive {
  /// [beginIosTask] and [endIosTask] are the iOS background task, passed in so
  /// this package keeps one channel per native feature.
  UploadKeepAlive({
    MethodChannel? channel,
    bool? isAndroid,
    bool? isIOS,
    Future<int?> Function()? beginIosTask,
    Future<void> Function(int id)? endIosTask,
  })  : _channel = channel ?? const MethodChannel(_channelName),
        _isAndroid = isAndroid ?? isAndroidHost,
        _isIOS = isIOS ?? isIOSHost,
        _beginIosTask = beginIosTask,
        _endIosTask = endIosTask;

  final MethodChannel _channel;
  final bool _isAndroid;
  final bool _isIOS;
  final Future<int?> Function()? _beginIosTask;
  final Future<void> Function(int id)? _endIosTask;
  int? _iosTask;

  /// Holds the process and shows [text]; [percent] is null while unknown.
  Future<void> show({required String text, int? percent}) async {
    if (_isAndroid) {
      await _invoke('show', {'text': text, 'percent': percent ?? -1});
    } else if (_isIOS && _iosTask == null) {
      _iosTask = await _beginIosTask?.call();
    }
  }

  /// Lets go of the process once nothing is uploading.
  Future<void> hide() async {
    if (_isAndroid) {
      await _invoke('hide', null);
      return;
    }
    final task = _iosTask;
    _iosTask = null;
    if (_isIOS && task != null) await _endIosTask?.call(task);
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
