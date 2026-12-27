// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Sending the debug log to the admins: what is sent, and the call that sends it.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_platform/platform.dart' show reportSystemName;

import '../../../api_failure.dart';
import '../../../diagnostics/debug_log.dart';
import '../../../diagnostics/debug_log_submission.dart';
import '../../../diagnostics/last_run.dart';
import '../../../diagnostics/report_header.dart';
import '../../../diagnostics/step_trail.dart';
import '../../../providers/providers.dart';
import '../../../providers/server_info.dart';
import '../../voice/providers/voice_controller.dart';

/// What a submission carries besides the note.
@immutable
class DebugLogContents {
  const DebugLogContents({
    required this.entries,
    required this.appVersion,
    required this.platform,
  });

  final int entries;
  final String appVersion;
  final String platform;
}

/// The platform name the admins read: the web build, or the operating system.
String debugLogPlatform() => kIsWeb ? 'web' : defaultTargetPlatform.name;

final debugLogContentsProvider = FutureProvider.autoDispose<DebugLogContents>((
  ref,
) async {
  final entries = ref.watch(debugLogProvider).length;
  final info = await ref.watch(appInfoProvider.future);
  return DebugLogContents(
    entries: entries,
    appVersion: info.buildNumber.isEmpty
        ? info.version
        : '${info.version}+${info.buildNumber}',
    platform: debugLogPlatform(),
  );
});

class DebugLogSender {
  DebugLogSender(this._ref);

  final Ref _ref;

  /// Sends the scrubbed log, headed by [reportHeader], with [note]; null on
  /// success, else the sentence to show.
  Future<String?> send(
    DebugLogContents contents,
    String note,
    ReportWindow window,
  ) async {
    // Saved too, so what is sent is also on disk if the upload takes the app down.
    final report = (_ref.read(debugLogProvider.notifier)..flush()).asReport();
    final mode = _ref.exists(serverInfoProvider)
        ? _ref.read(serverInfoProvider).valueOrNull?.debugLogging
        : null;
    final header = reportHeader(
      sentAt: DateTime.now(),
      appVersion: contents.appVersion,
      system: reportSystemName,
      window: window,
      call: describeCall(
        _ref.exists(voiceControllerProvider)
            ? _ref.read(voiceControllerProvider)
            : null,
      ),
      lastRunEndedOnScreen: LastRun.endedOnScreen,
      serverLogging: mode?.wire,
    );
    try {
      await _ref
          .read(apiProvider)
          .submitDebugLog(
            log:
                header +
                debugLogSubmission(
                  report,
                  maxBytes:
                      debugLogSubmissionMaxBytes - utf8.encode(header).length,
                ),
            note: note.trim(),
            appVersion: contents.appVersion,
            platform: contents.platform,
          );
      return null;
    } on Object catch (e, stack) {
      return reportFailureSentence(
        api.LogTag.ui,
        'send the debug log',
        e,
        stack,
      );
    }
  }
}

final debugLogSenderProvider = Provider<DebugLogSender>(DebugLogSender.new);
