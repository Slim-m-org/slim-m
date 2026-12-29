// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The caller's per-file ceiling and the one sentence for a file over it.
library;

import '../../../format.dart';

/// The most one file may weigh, and whether a trial account is what says so.
typedef AttachmentLimit = ({int bytes, bool trial});

/// The sentence for [name] when [length] is over [limit], else null.
String? oversizeRefusal(String name, int? length, AttachmentLimit? limit) {
  if (length == null || limit == null || length <= limit.bytes) return null;
  return '$name is ${formatByteSize(length)}, over ${_whose(limit)} limit of '
      '${formatByteSize(limit.bytes)} per file.';
}

/// The files of one arrival that are over the limit, told in one short sentence.
class OversizeFiles {
  final _names = <String>[];
  int _length = 0;
  AttachmentLimit? _limit;

  void add(String name, int length, AttachmentLimit limit) {
    _names.add(name);
    _length = length;
    _limit = limit;
  }

  String? get sentence {
    final limit = _limit;
    if (limit == null) return null;
    if (_names.length == 1) {
      return oversizeRefusal(_names.single, _length, limit);
    }
    final who = _names.length == 2
        ? '${_names[0]} and ${_names[1]}'
        : '${_names[0]}, ${_names[1]} and ${_names.length - 2} more';
    return '$who are over ${_whose(limit)} limit of '
        '${formatByteSize(limit.bytes)} per file.';
  }
}

String _whose(AttachmentLimit limit) =>
    limit.trial ? "your trial account's" : "this server's";
