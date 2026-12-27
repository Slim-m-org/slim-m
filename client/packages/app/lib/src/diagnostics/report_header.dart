// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The few lines that head a sent report: when, on what, and in what state.
/// They travel inside the log text, so every server keeps them (decision 0170).
library;

/// The window the report was sent from, in logical pixels.
typedef ReportWindow = ({
  double width,
  double height,
  double pixelRatio,
  double textScale,
});

/// [at] as a date, a time and the zone, such as `2026-12-27 14:03:11 UTC+01:00 (CET)`.
String reportTime(DateTime at, {Duration? offset, String? zone}) {
  final shift = offset ?? at.timeZoneOffset;
  final name = zone ?? at.timeZoneName;
  String two(int n) => n.toString().padLeft(2, '0');
  final sign = shift.isNegative ? '-' : '+';
  final minutes = shift.inMinutes.abs();
  return '${at.year}-${two(at.month)}-${two(at.day)} '
      '${two(at.hour)}:${two(at.minute)}:${two(at.second)} '
      'UTC$sign${two(minutes ~/ 60)}:${two(minutes % 60)} ($name)';
}

String reportHeader({
  required DateTime sentAt,
  required String appVersion,
  required String system,
  required ReportWindow window,
  required String call,
  required bool? lastRunEndedOnScreen,
  String? serverLogging,
}) {
  final lines = [
    'Sent: ${reportTime(sentAt)}',
    'App: $appVersion on $system',
    'Window: ${window.width.round()}x${window.height.round()} '
        'at ${window.pixelRatio.toStringAsFixed(2)}x, '
        'text ${window.textScale.toStringAsFixed(2)}x',
    'Call: $call',
    if (lastRunEndedOnScreen != null)
      'Last run: ${lastRunEndedOnScreen ? 'ended while on screen' : 'quit or not on screen when it ended'}',
    if (serverLogging != null) 'Space server logging: $serverLogging',
  ];
  return '${lines.join('\n')}\n\n';
}
