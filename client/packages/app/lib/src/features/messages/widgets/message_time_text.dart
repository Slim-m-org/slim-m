// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The words for a moment written into a message as `<t:seconds:style>`.
library;

import 'dart:ui' show PlatformDispatcher;

import 'package:clock/clock.dart';

import '../../../format.dart';
import 'message_inline_nodes.dart';

const _months = [
  'January', 'February', 'March', 'April', 'May', 'June', //
  'July', 'August', 'September', 'October', 'November', 'December',
];
const _weekdays = [
  'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', //
  'Saturday', 'Sunday',
];

final _timePattern = RegExp(r'<t:(-?[0-9]{1,17})(?::([tTdDfFsSR]))?>');

/// As far as a date reaches, 100 million days either side of 1970.
const _maxSeconds = 8640000000000;

/// The time written at [at] in [text], if one is.
({InlineTime node, int end})? timeTokenAt(String text, int at) {
  final match = _timePattern.matchAsPrefix(text, at);
  final seconds = int.tryParse(match?.group(1) ?? '');
  if (match == null || seconds == null || seconds.abs() > _maxSeconds) {
    return null;
  }
  return (node: InlineTime(seconds, match.group(2) ?? 'f'), end: match.end);
}

String _day(DateTime at) => '${_months[at.month - 1]} ${at.day}, ${at.year}';

/// [time] as its style has it. Without [use24Hour] it follows the device.
String describeTime(InlineTime time, {bool? use24Hour, DateTime? now}) {
  final at = DateTime.fromMillisecondsSinceEpoch(time.seconds * 1000);
  final is24 = use24Hour ?? PlatformDispatcher.instance.alwaysUse24HourFormat;
  String hours({bool seconds = false}) =>
      formatClock(at, use24Hour: is24, seconds: seconds);
  // The app writes a date in numbers this way everywhere, for 04/05 is two days.
  String numbers() =>
      '${at.year}-${'${at.month}'.padLeft(2, '0')}-${'${at.day}'.padLeft(2, '0')}';
  return switch (time.style) {
    't' => hours(),
    'T' => hours(seconds: true),
    'd' => numbers(),
    'D' => _day(at),
    'F' => '${_weekdays[at.weekday - 1]}, ${_day(at)} at ${hours()}',
    's' => '${numbers()}, ${hours()}',
    'S' => '${numbers()}, ${hours(seconds: true)}',
    'R' => _relative(at.difference(now ?? clock.now())),
    _ => '${_day(at)} at ${hours()}',
  };
}

/// "in 5 minutes", "4 years ago", rounded: an hour and 59 minutes are two hours.
String _relative(Duration ahead) {
  final seconds = ahead.inSeconds.abs();
  if (seconds == 0) return 'now';
  int rounded(int unit) => (seconds / unit).round();
  const minute = 60, hour = 60 * minute, day = 24 * hour;
  final (count, unit) = switch (seconds) {
    < minute => (seconds, 'second'),
    _ when rounded(minute) < 60 => (rounded(minute), 'minute'),
    _ when rounded(hour) < 24 => (rounded(hour), 'hour'),
    _ when rounded(day) < 30 => (rounded(day), 'day'),
    _ when rounded(30 * day) < 12 => (rounded(30 * day), 'month'),
    _ => (rounded(365 * day), 'year'),
  };
  final words = '$count $unit${count == 1 ? '' : 's'}';
  return ahead.isNegative ? '$words ago' : 'in $words';
}
