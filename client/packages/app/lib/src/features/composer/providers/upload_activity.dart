// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Every attachment upload running in this session, summed for the global
/// pill and for the system's hold on the process while the app is minimized.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_platform/platform.dart';

import '../../../push/providers/push_channel_providers.dart';

/// How many uploads run and how far along they are together.
class UploadActivitySummary {
  const UploadActivitySummary({
    this.files = 0,
    this.sent = 0,
    this.total = 0,
    this.channelIds = const {},
  });

  final int files;
  final int sent;
  final int total;

  /// Channels whose composer holds a running upload.
  final Set<String> channelIds;

  bool get isActive => files > 0;

  /// 0 to 100, or null before any file reports a size.
  int? get percent =>
      total <= 0 ? null : (sent / total * 100).clamp(0, 100).floor();

  /// "Uploading 2 files, 45%".
  String get label {
    final noun = files == 1 ? 'file' : 'files';
    final p = percent;
    return p == null ? 'Uploading $files $noun' : 'Uploading $files $noun, $p%';
  }
}

class _Entry {
  _Entry(this.channelId, this.total);

  final String channelId;
  final int total;
  int sent = 0;
}

/// Tracks running uploads and mirrors them into the platform keep-alive.
///
/// The keep-alive is refreshed when the file count changes or the percentage
/// moves, and at most once per [minInterval], so a fast upload does not
/// rewrite a notification on every chunk.
class UploadActivity extends StateNotifier<UploadActivitySummary> {
  UploadActivity(
    this._keepAlive, {
    this.minInterval = const Duration(seconds: 1),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now,
       super(const UploadActivitySummary());

  final UploadKeepAlive _keepAlive;
  final Duration minInterval;
  final DateTime Function() _clock;
  final Map<String, _Entry> _entries = {};
  DateTime? _lastShown;
  String? _lastLabel;

  void begin(String id, {required String channelId, required int total}) {
    _entries[id] = _Entry(channelId, total);
    _publish(force: true);
  }

  void progress(String id, int sent) {
    final entry = _entries[id];
    if (entry == null) return;
    entry.sent = sent;
    _publish();
  }

  void end(String id) {
    if (_entries.remove(id) == null) return;
    _publish(force: true);
  }

  /// Runs [upload] counted as one running file; [upload] is handed the callback to report bytes sent.
  Future<T> track<T>(
    String id, {
    required String channelId,
    required int total,
    required Future<T> Function(void Function(int sent) report) upload,
  }) async {
    begin(id, channelId: channelId, total: total);
    try {
      return await upload((sent) => progress(id, sent));
    } finally {
      end(id);
    }
  }

  void _publish({bool force = false}) {
    final summary = UploadActivitySummary(
      files: _entries.length,
      sent: _entries.values.fold(0, (a, e) => a + e.sent),
      total: _entries.values.fold(0, (a, e) => a + e.total),
      channelIds: {for (final e in _entries.values) e.channelId},
    );
    final changedPercent = summary.percent != state.percent;
    state = summary;
    if (!summary.isActive) {
      _lastLabel = null;
      _lastShown = null;
      _keepAlive.hide();
      return;
    }
    final now = _clock();
    final due =
        _lastShown == null || now.difference(_lastShown!) >= minInterval;
    if (!(force || (changedPercent && due)) || summary.label == _lastLabel) {
      return;
    }
    _lastShown = now;
    _lastLabel = summary.label;
    _keepAlive.show(text: summary.label, percent: summary.percent);
  }

  @override
  void dispose() {
    if (_entries.isNotEmpty) _keepAlive.hide();
    super.dispose();
  }
}

final uploadKeepAliveProvider = Provider<UploadKeepAlive>((ref) {
  final apns = ref.watch(apnsTokenChannelProvider);
  return UploadKeepAlive(
    beginIosTask: apns.beginBackgroundTask,
    endIosTask: apns.endBackgroundTask,
  );
});

final uploadActivityProvider =
    StateNotifierProvider<UploadActivity, UploadActivitySummary>(
      (ref) => UploadActivity(ref.watch(uploadKeepAliveProvider)),
    );
