// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Reading the `Date` header of a reply, which every HTTP server sets.
library;

const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

final _imfFixdate = RegExp(
  r'^[A-Za-z]{3}, (\d{1,2}) ([A-Za-z]{3}) (\d{4}) (\d{2}):(\d{2}):(\d{2}) GMT$',
);

/// The instant an IMF-fixdate such as "Tue, 08 Dec 2026 13:49:00 GMT" names, or null when [value] is not one.
DateTime? parseHttpDate(String? value) {
  final m = _imfFixdate.firstMatch(value?.trim() ?? '');
  if (m == null) return null;
  final month = _months.indexOf(m[2]!) + 1;
  if (month == 0) return null;
  return DateTime.utc(
    int.parse(m[3]!),
    month,
    int.parse(m[1]!),
    int.parse(m[4]!),
    int.parse(m[5]!),
    int.parse(m[6]!),
  );
}
