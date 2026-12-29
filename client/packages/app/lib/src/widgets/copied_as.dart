// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Gives something drawn in place of text the words a mouse selection copies.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// [child], which stands in selectable text for [words]: a selection takes all of them or none.
class CopiedAs extends StatefulWidget {
  const CopiedAs(this.words, {super.key, required this.child});

  final String words;
  final Widget child;

  @override
  State<CopiedAs> createState() => _CopiedAsState();
}

class _CopiedAsState extends State<CopiedAs> {
  late final _whole = _WholeWords(() => widget.words);

  @override
  void dispose() {
    _whole.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (SelectionContainer.maybeOf(context) == null) return widget.child;
    return Stack(
      children: [
        widget.child,
        Positioned.fill(
          child: ExcludeSemantics(
            child: IgnorePointer(
              child: SelectionContainer(
                delegate: _whole,
                child: const FittedBox(fit: BoxFit.fill, child: _Unseen()),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Answers for the one unseen character with the words it stands for.
class _WholeWords extends StaticSelectionContainerDelegate {
  _WholeWords(this.words);

  final String Function() words;

  @override
  SelectedContent? getSelectedContent() {
    final taken = super.getSelectedContent()?.plainText ?? '';
    return taken.isEmpty ? null : SelectedContent(plainText: words());
  }
}

/// One character that is selected but never painted, so that no selection can end inside it. Not
/// a [Text], so a search for what is shown does not find it.
class _Unseen extends LeafRenderObjectWidget {
  const _Unseen();

  static const _span = TextSpan(
    text: 'M',
    style: TextStyle(color: Colors.transparent),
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
      ..textDirection = Directionality.of(context)
      ..registrar = SelectionContainer.maybeOf(context)
      ..selectionColor = _highlight(context);
  }
}
