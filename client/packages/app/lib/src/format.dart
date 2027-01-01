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

/// The English name of the month [at] falls in.
String monthName(DateTime at) => const [
  'January', 'February', 'March', 'April', 'May', 'June', //
  'July', 'August', 'September', 'October', 'November', 'December',
][at.month - 1];

/// `Jan` to `Dec`.
String monthShort(DateTime at) => monthName(at).substring(0, 3);

/// How many calendar days [to] is after [from], by their dates alone.
///
/// Counted in UTC: two local midnights can lie 23 hours apart, which is no day.
int calendarDaysBetween(DateTime from, DateTime to) => DateTime.utc(
  to.year,
  to.month,
  to.day,
).difference(DateTime.utc(from.year, from.month, from.day)).inDays;

/// When something in a list last moved, as short as it stays clear: the clock
/// today, `Yesterday`, the weekday within a week, then `Mar 12` with its year
/// once that is another one. [now] says which day today is.
String formatListTime(
  int epochMs, {
  required DateTime now,
  required bool use24Hour,
}) {
  final at = DateTime.fromMillisecondsSinceEpoch(epochMs);
  final days = calendarDaysBetween(at, now);
  if (days <= 0) return formatClock(at, use24Hour: use24Hour);
  if (days == 1) return 'Yesterday';
  if (days < 7) return weekdayName(at).substring(0, 3);
  final day = '${monthShort(at)} ${at.day}';
  return at.year == now.year ? day : '$day, ${at.year}';
}

/// "today", "yesterday", "Sat" or "12 Oct" for a call's start; [short] keeps
/// it to the weekday form for a row.
String callDayLabel(int epochMs, {required int now, bool short = false}) {
  final day = DateTime.fromMillisecondsSinceEpoch(epochMs);
  final days = calendarDaysBetween(
    day,
    DateTime.fromMillisecondsSinceEpoch(now),
  );
  if (days <= 0) return short ? 'Today' : 'today';
  if (days == 1) return short ? 'Yest.' : 'yesterday';
  if (days < 7) return weekdayName(day).substring(0, 3);
  return '${day.day} ${monthShort(day)}';
}

/// `Saturday, 14:05`: a moment within the next week, local time.
String formatWeekdayTime(int epochMs, {required bool use24Hour}) {
  final at = DateTime.fromMillisecondsSinceEpoch(epochMs);
  return '${weekdayName(at)}, ${formatClock(at, use24Hour: use24Hour)}';
}

/// The hours, minutes and seconds a [Duration] breaks into, for the labels
/// here and the ticking call clock, which each word them differently.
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
/// or the length of a clip, a track or a voice message.
String formatPlaybackTime(Duration d) {
  final parts = decomposeDuration(d.isNegative ? Duration.zero : d);
  final ss = parts.seconds.toString().padLeft(2, '0');
  if (parts.hours == 0) return '${parts.minutes}:$ss';
  return '${parts.hours}:${parts.minutes.toString().padLeft(2, '0')}:$ss';
}

/// `4m 12s`, or `12s` under a minute, on a call's card in a chat.
String formatCallLength(int durationMs) {
  final seconds = durationMs ~/ 1000;
  final minutes = seconds ~/ 60;
  return minutes == 0 ? '${seconds}s' : '${minutes}m ${seconds % 60}s';
}

/// `1 hr 4 min`, `12 min` or `30 sec`, in the recap of a call just left.
String formatCallRecapLength(Duration d) {
  final parts = decomposeDuration(d);
  if (parts.hours > 0) {
    final plural = parts.hours == 1 ? '' : 's';
    return '${parts.hours} hr$plural ${parts.minutes} min';
  }
  if (parts.minutes > 0) return '${parts.minutes} min';
  return '${parts.seconds} sec';
}

/// A soundboard clip's length to a tenth of a second, `1.5 s`: clips are at
/// most 5 s, where [formatPlaybackTime]'s whole seconds would read `0:01`.
String formatClipLength(int durationMs) =>
    '${((durationMs < 0 ? 0 : durationMs) / 1000).toStringAsFixed(1)} s';

/// "about 3 minutes": what is known this roughly should not look exact.
String roughTime(int seconds) {
  if (seconds < 60) return 'less than a minute';
  final minutes = (seconds / 60).round();
  if (minutes < 90) return 'about ${countOf(minutes, 'minute', 'minutes')}';
  final hours = (minutes / 60).round();
  if (hours < 48) return 'about ${countOf(hours, 'hour', 'hours')}';
  return 'about ${countOf((hours / 24).round(), 'day', 'days')}';
}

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

/// `1 channel`, `1,204 channels`.
String countOf(int n, String one, String many) =>
    '${formatCount(n)} ${n == 1 ? one : many}';
