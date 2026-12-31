// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whom a copied text means, as the column beside that text keeps it.
library;

import 'dart:convert';

import 'package:slimm_api/api.dart' as api;

/// Null for nobody, which is what every text written here has.
String? encodeMentions(List<api.CopiedMention> mentions) =>
    mentions.isEmpty ? null : jsonEncode(mentions);

/// Nobody for no text and for text this build cannot read.
List<api.CopiedMention> decodeMentions(String? raw) {
  if (raw == null) return const [];
  try {
    return api.CopiedMention.listFrom(jsonDecode(raw));
  } on FormatException catch (error, stack) {
    api.AppLog.swallowed(
      api.LogTag.data,
      'Could not read whom a stored message means',
      error,
      stack,
    );
    return const [];
  }
}
