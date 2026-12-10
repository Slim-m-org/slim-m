// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An attachment's file name cut in the middle, with the full name on hover
/// and for a screen reader.
library;

import 'package:flutter/material.dart';

import '../file_name.dart';
import '../routing/breakpoints.dart';

/// How much of a name shows: [wide] is 10 + 5, [compact] 6 + 4, and
/// [roomy] (a viewer header) keeps more of both.
enum FileNameRoom {
  normal(wide: (10, 5), compact: (6, 4)),
  roomy(wide: (24, 10), compact: (16, 8));

  const FileNameRoom({required this.wide, required this.compact});
  final (int, int) wide;
  final (int, int) compact;
}

class ShortFileName extends StatelessWidget {
  const ShortFileName(
    this.name, {
    super.key,
    required this.style,
    this.suffix = '',
    this.room = FileNameRoom.normal,
    this.textAlign,
  });

  final String name;

  /// Text after the name that is never cut, such as " · 1.5 MB".
  final String suffix;
  final TextStyle style;
  final FileNameRoom room;
  final TextAlign? textAlign;

  @override
  Widget build(BuildContext context) {
    final compact = LayoutClass.of(context) == LayoutClass.compact;
    final (head, tail) = compact ? room.compact : room.wide;
    final short = shortFileName(name, head: head, tail: tail);
    final text = Text(
      '$short$suffix',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: textAlign,
      style: style,
    );
    if (short == name) return text;
    final full = '$name$suffix';
    return Tooltip(
      message: full,
      excludeFromSemantics: true,
      child: Semantics(
        label: full,
        child: ExcludeSemantics(child: text),
      ),
    );
  }
}
