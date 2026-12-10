// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Shortening a long file name in the middle, so its start and its extension
/// both stay readable.
library;

import 'package:flutter/widgets.dart';

/// The longest tail after a dot still treated as an extension.
const _maxExtensionLength = 10;

/// [name] with the middle of its stem cut to `head…tail`, extension kept.
///
/// Counts characters, not code units, so emoji and CJK never split. A name
/// that would not get shorter is returned as is. `a.tar.gz` keeps `.gz` only.
String shortFileName(String name, {required int head, required int tail}) {
  final dot = name.lastIndexOf('.');
  final hasExtension =
      dot > 0 &&
      name.length - dot - 1 <= _maxExtensionLength &&
      dot < name.length - 1;
  final stem = hasExtension ? name.substring(0, dot) : name;
  final extension = hasExtension ? name.substring(dot) : '';
  final chars = stem.characters;
  if (chars.length <= head + tail + 1) return name;
  return '${chars.take(head)}…${chars.takeLast(tail)}$extension';
}
