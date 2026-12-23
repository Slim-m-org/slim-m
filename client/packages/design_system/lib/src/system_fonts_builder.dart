// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Builds again when a font arrives, for whatever measures text before it is laid out.
///
/// On the web an emoji font is only fetched once a text needs it. Flutter then lays text out
/// again, but a paragraph keeps the intrinsic width it measured without the font, and a width
/// worked out while building is as stale. [builder] is given a number that changes with each
/// font: as the key of a [Text] it has the paragraph measured afresh.
library;

import 'package:flutter/widgets.dart';

class SystemFontsBuilder extends StatefulWidget {
  const SystemFontsBuilder({super.key, required this.builder});

  final Widget Function(BuildContext context, int fonts) builder;

  @override
  State<SystemFontsBuilder> createState() => _SystemFontsBuilderState();
}

class _SystemFontsBuilderState extends State<SystemFontsBuilder> {
  int _fonts = 0;

  @override
  void initState() {
    super.initState();
    PaintingBinding.instance.systemFonts.addListener(_fontsChanged);
  }

  @override
  void dispose() {
    PaintingBinding.instance.systemFonts.removeListener(_fontsChanged);
    super.dispose();
  }

  void _fontsChanged() => setState(() => _fonts++);

  @override
  Widget build(BuildContext context) => widget.builder(context, _fonts);
}
