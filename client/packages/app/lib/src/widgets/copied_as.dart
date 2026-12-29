// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Gives something drawn in place of text the words a mouse selection copies.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// [child], which stands in selectable text for [words]: selecting across it copies them.
class CopiedAs extends StatelessWidget {
  const CopiedAs(this.words, {super.key, required this.child});

  final String words;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (SelectionContainer.maybeOf(context) == null) return child;
    return Stack(
      children: [
        child,
        Positioned.fill(
          child: ExcludeSemantics(
            child: IgnorePointer(
              child: FittedBox(fit: BoxFit.fill, child: _UnseenWords(words)),
            ),
          ),
        ),
      ],
    );
  }
}

/// Text that is selected and copied but never painted. Not a [Text], so a search for what is
/// shown does not find it.
class _UnseenWords extends LeafRenderObjectWidget {
  const _UnseenWords(this.words);

  final String words;

  TextSpan get _span => TextSpan(
    text: words,
    style: const TextStyle(color: Colors.transparent),
  );

  Color _highlight(BuildContext context) =>
      DefaultSelectionStyle.of(context).selectionColor ??
      DefaultSelectionStyle.defaultColor;

  @override
  RenderParagraph createRenderObject(BuildContext context) => RenderParagraph(
    _span,
    textDirection: Directionality.of(context),
    registrar: SelectionContainer.maybeOf(context),
    selectionColor: _highlight(context),
  );

  @override
  void updateRenderObject(BuildContext context, RenderParagraph renderObject) {
    renderObject
      ..text = _span
      ..textDirection = Directionality.of(context)
      ..registrar = SelectionContainer.maybeOf(context)
      ..selectionColor = _highlight(context);
  }
}
