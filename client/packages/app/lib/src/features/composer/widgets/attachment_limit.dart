// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The caller's per-file ceiling and the one sentence for a file over it.
library;

import '../../../format.dart';

/// The most one file may weigh, and whether a trial account is what says so.
typedef AttachmentLimit = ({int bytes, bool trial});

/// The sentence for [name] when [length] is over [limit], else null.
String? oversizeRefusal(String name, int? length, AttachmentLimit? limit) {
  if (length == null || limit == null || length <= limit.bytes) return null;
  final whose = limit.trial ? "your trial account's" : "this server's";
  return '$name is ${formatByteSize(length)}, over $whose limit of '
      '${formatByteSize(limit.bytes)} per file.';
}
