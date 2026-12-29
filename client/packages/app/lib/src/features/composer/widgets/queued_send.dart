// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A send pressed while files were still on their way, held until they arrive.
library;

import 'dart:async';

import 'staged_attachment_model.dart';

class QueuedSend {
  QueuedSend(this._holdKeepAlive);

  /// Holds the process alive while a queued send waits and runs; returns its release.
  final void Function() Function()? _holdKeepAlive;
  void Function()? _release;

  Future<void> Function(StagedSend staged)? _send;

  /// The files that were staged when Send was pressed; later ones belong to the next message.
  Set<String> _files = const {};

  bool get isWaiting => _send != null;

  bool waitsFor(String localId) => isWaiting && _files.contains(localId);

  void hold(
    Future<void> Function(StagedSend staged) send,
    Iterable<String> files,
  ) {
    _send = send;
    _files = {...files};
    keepAlive();
  }

  void keepAlive() {
    if (isWaiting) _release ??= _holdKeepAlive?.call();
  }

  void _letGo() {
    final release = _release;
    _release = null;
    release?.call();
  }

  void cancel() {
    _send = null;
    _letGo();
  }

  /// Sends through [sendReady] once every file waited for in [items] has uploaded.
  void flush(
    List<StagedAttachment> items,
    Future<void> Function(
      Future<void> Function(StagedSend staged) send,
      Set<String> only,
    )
    sendReady,
  ) {
    final send = _send;
    if (send == null) return;
    final waitedFor = items.where((a) => _files.contains(a.localId)).toList();
    if (waitedFor.any((a) => a is! UploadedAttachment)) {
      // Only a retry or a removal moves it on, so nothing needs the process kept alive.
      if (!items.any((a) => a is UploadingAttachment)) _letGo();
      return;
    }
    _send = null;
    final files = _files;
    _files = const {};
    final done = waitedFor.isEmpty
        ? send(const StagedSend.dropped())
        : sendReady(send, files);
    unawaited(done.whenComplete(_letGo));
  }
}
