// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Small formatting helpers with no state and no dependency on `intl`,
/// matching `formatMessageTime` in `widgets/message_row_identity.dart`.
library;

/// `YYYY-MM-DD HH:mm` or `YYYY-MM-DD h:mm AM/PM`, local time, following
/// [use24Hour] - resolved once per caller from `resolveUse24Hour` in
/// `providers/display_preferences.dart`, since this file has no widget
/// context of its own to read it from. Used wherever a screen shows a Unix
/// millisecond timestamp that is not a message (a report, an invite, a
/// role) and so has no chat-specific "today" shorthand to reach for.
String formatDateTime(int epochMs, {required bool use24Hour}) {
  final dt = DateTime.fromMillisecondsSinceEpoch(epochMs);
  final y = dt.year.toString().padLeft(4, '0');
  final mo = dt.month.toString().padLeft(2, '0');
  final d = dt.day.toString().padLeft(2, '0');
  return '$y-$mo-$d ${formatClock(dt, use24Hour: use24Hour)}';
}

/// `YYYY-MM-DD`, local time.
String formatDay(int epochMs) {
  final dt = DateTime.fromMillisecondsSinceEpoch(epochMs);
  final y = dt.year.toString().padLeft(4, '0');
  final mo = dt.month.toString().padLeft(2, '0');
  final d = dt.day.toString().padLeft(2, '0');
  return '$y-$mo-$d';
}

/// `HH:mm` or `h:mm AM/PM` following [use24Hour]. The 12-hour form joins its
/// suffix with a no-break space so a line never wraps inside the time.
/// [seconds] adds `:ss` for spans too short for minutes to tell apart.
String formatClock(
  DateTime dt, {
  required bool use24Hour,
  bool seconds = false,
}) {
  final minute = dt.minute.toString().padLeft(2, '0');
  final tail = seconds ? ':${dt.second.toString().padLeft(2, '0')}' : '';
  if (use24Hour) return '${dt.hour.toString().padLeft(2, '0')}:$minute$tail';
  final hour12 = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
  final suffix = dt.hour < 12 ? 'AM' : 'PM';
  return '$hour12:$minute$tail\u00A0$suffix';
}

/// The English name of the weekday [at] falls on.
String weekdayName(DateTime at) => const [
  'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', //
  'Saturday', 'Sunday',
][at.weekday - 1];

const _monthsShort = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// When something in a list last moved, as short as it stays clear: the clock
/// today, `Yesterday`, the weekday within a week, then `Mar 12` with its year
/// once that is another one. [now] says which day today is.
String formatListTime(
  int epochMs, {
  required DateTime now,
  required bool use24Hour,
}) {
  final at = DateTime.fromMillisecondsSinceEpoch(epochMs);
  // Counted in UTC, where no day is an hour short.
  final days = DateTime.utc(
    now.year,
    now.month,
    now.day,
  ).difference(DateTime.utc(at.year, at.month, at.day)).inDays;
  if (days <= 0) return formatClock(at, use24Hour: use24Hour);
  if (days == 1) return 'Yesterday';
  if (days < 7) return weekdayName(at).substring(0, 3);
  final day = '${_monthsShort[at.month - 1]} ${at.day}';
  return at.year == now.year ? day : '$day, ${at.year}';
}

/// `Saturday, 14:05`: a moment within the next week, local time.
String formatWeekdayTime(int epochMs, {required bool use24Hour}) {
  final at = DateTime.fromMillisecondsSinceEpoch(epochMs);
  return '${weekdayName(at)}, ${formatClock(at, use24Hour: use24Hour)}';
}

/// The hours/minutes/seconds a [Duration] breaks into, shared by
/// `CallDuration`'s ticking clock and `formatCallDuration`'s fixed recap
/// string (`widgets/call_participant_tiles.dart` and
/// `widgets/call_recap_card.dart`), which show that breakdown differently on
/// purpose - only the arithmetic to get h/m/s out of the same [Duration] was
/// duplicated.
({int hours, int minutes, int seconds}) decomposeDuration(Duration d) =>
    (hours: d.inHours, minutes: d.inMinutes % 60, seconds: d.inSeconds % 60);

/// "just now", "5m ago", "3h ago", "2d ago" for an [elapsed] age, the single
/// threshold table every relative timestamp in the app shares. [seconds] adds
/// a seconds tier after the first thirty, [weeks] replaces days from seven.
String formatRelativeAge(
  Duration elapsed, {
  bool seconds = false,
  bool weeks = false,
}) {
  if (seconds && elapsed.inSeconds >= 30 && elapsed.inMinutes < 1) {
    return '${elapsed.inSeconds}s ago';
  }
  if (elapsed.inMinutes < 1) return 'just now';
  if (elapsed.inHours < 1) return '${elapsed.inMinutes}m ago';
  if (elapsed.inDays < 1) return '${elapsed.inHours}h ago';
  if (weeks && elapsed.inDays >= 7) return '${elapsed.inDays ~/ 7}w ago';
  return '${elapsed.inDays}d ago';
}

/// [formatRelativeAge] for a Unix-millisecond timestamp, against [now].
String formatRelativeAgeMs(int epochMs, {DateTime? now, bool weeks = false}) =>
    formatRelativeAge(
      (now ?? DateTime.now()).difference(
        DateTime.fromMillisecondsSinceEpoch(epochMs),
      ),
      weeks: weeks,
    );

/// How long is left, in the coarsest unit that is still true.
///
/// Coarse on purpose: a timeout is not a countdown anybody should watch, and
/// a badge re-rendering a ticking second would be movement with no meaning.
String formatRemaining(Duration remaining) {
  if (remaining.isNegative) return 'moments';
  if (remaining.inHours >= 24) return '${remaining.inDays}d';
  if (remaining.inMinutes >= 60) return '${remaining.inHours}h';
  if (remaining.inMinutes >= 1) return '${remaining.inMinutes}m';
  return '${remaining.inSeconds}s';
}

/// `m:ss`, or `h:mm:ss` from an hour up, clamped at zero: a playback position
/// or a clip length, the one form the watch bar and the video controls share.
String formatPlaybackTime(Duration d) {
  final parts = decomposeDuration(d.isNegative ? Duration.zero : d);
  final ss = parts.seconds.toString().padLeft(2, '0');
  if (parts.hours == 0) return '${parts.minutes}:$ss';
  return '${parts.hours}:${parts.minutes.toString().padLeft(2, '0')}:$ss';
}

/// A soundboard clip's length to a tenth of a second, `1.5 s`: clips are at
/// most 5 s, where [formatPlaybackTime]'s whole seconds would read `0:01`.
String formatClipLength(int durationMs) =>
    '${((durationMs < 0 ? 0 : durationMs) / 1000).toStringAsFixed(1)} s';

/// `1.2 MB`, `2 GB`: whole bytes, one decimal from KB up that a whole value
/// drops, in binary steps to TB. The one byte-size label on every screen.
String formatByteSize(int bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final text = value.toStringAsFixed(unit == 0 ? 0 : 1);
  return '${text.endsWith('.0') ? text.substring(0, text.length - 2) : text} ${units[unit]}';
}

/// `12,345`: a count with its thousands set apart.
String formatCount(int n) {
  final digits = n.toString();
  final buffer = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) buffer.write(',');
    buffer.write(digits[i]);
  }
  return buffer.toString();
}
