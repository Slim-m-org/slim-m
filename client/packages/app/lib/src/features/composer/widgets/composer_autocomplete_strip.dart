// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The suggestions for an `@`, `#` or `:` trigger as one row of chips above the
/// field, which a window under [kCompactWidth] gets in place of the list.
///
/// One row because a compact window with the keyboard up has about half a
/// screen left, and a list in it covers the conversation being answered. A
/// slash or bot command keeps the list at every width: a command is chosen by
/// its description, which a chip has no room for.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import 'composer_autocomplete.dart';
import 'composer_autocomplete_items.dart';
import 'composer_autocomplete_leading.dart';
import 'composer_autocomplete_query.dart';

/// How far a chip's fill stops short of the row above and below it.
const double _chipInset = AppSpacing.s4;

/// The widest a chip's name is drawn before it is cut, so one long name
/// cannot take the whole row.
const double _maxLabelWidth = 160;

/// Whether [kind]'s suggestions are drawn as the strip in this window.
bool autocompleteUsesStrip(BuildContext context, AutocompleteKind? kind) =>
    MediaQuery.sizeOf(context).width < kCompactWidth &&
    (kind == AutocompleteKind.emoji ||
        kind == AutocompleteKind.mention ||
        kind == AutocompleteKind.channel);

/// The open trigger's suggestions, as the strip or the list.
class ComposerSuggestions extends StatelessWidget {
  const ComposerSuggestions({
    super.key,
    required this.kind,
    required this.suggestions,
    required this.selected,
    required this.onPick,
    required this.onHover,
  });

  final AutocompleteKind? kind;
  final List<AutocompleteSuggestion> suggestions;
  final int selected;
  final void Function(AutocompleteSuggestion) onPick;
  final void Function(int) onHover;

  @override
  Widget build(BuildContext context) => autocompleteUsesStrip(context, kind)
      ? ComposerAutocompleteStrip(
          suggestions: suggestions,
          selected: selected,
          onPick: onPick,
          onHover: onHover,
        )
      : ComposerAutocomplete(
          suggestions: suggestions,
          selected: selected,
          onPick: onPick,
          onHover: onHover,
        );
}

class ComposerAutocompleteStrip extends StatelessWidget {
  const ComposerAutocompleteStrip({
    super.key,
    required this.suggestions,
    required this.selected,
    required this.onPick,
    required this.onHover,
  });

  final List<AutocompleteSuggestion> suggestions;
  final int selected;
  final void Function(AutocompleteSuggestion) onPick;
  final void Function(int) onHover;

  /// The names more than one suggestion carries, which a chip alone cannot
  /// tell apart.
  Set<String> get _sharedLabels {
    final seen = <String>{};
    return {
      for (final suggestion in suggestions)
        if (!seen.add(suggestion.label)) suggestion.label,
    };
  }

  @override
  Widget build(BuildContext context) {
    if (suggestions.isEmpty) return const SizedBox.shrink();
    final shared = _sharedLabels;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.s8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        // Chips run through the pane gutter to the screen edge, so the row reads as one that scrolls.
        clipBehavior: Clip.none,
        child: Row(
          spacing: AppSpacing.s8,
          children: [
            for (final (i, suggestion) in suggestions.indexed)
              _Chip(
                suggestion: suggestion,
                selected: i == selected,
                showDetail: shared.contains(suggestion.label),
                onTap: () => onPick(suggestion),
                onHover: () => onHover(i),
              ),
          ],
        ),
      ),
    );
  }
}

class _Chip extends StatefulWidget {
  const _Chip({
    required this.suggestion,
    required this.selected,
    required this.showDetail,
    required this.onTap,
    required this.onHover,
  });

  final AutocompleteSuggestion suggestion;
  final bool selected;

  /// Draws the muted detail after the name, for a name another chip shares.
  final bool showDetail;
  final VoidCallback onTap;
  final VoidCallback onHover;

  @override
  State<_Chip> createState() => _ChipState();
}

class _ChipState extends State<_Chip> {
  @override
  void didUpdateWidget(_Chip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected && !oldWidget.selected) _scrollIntoView();
  }

  /// Moves the row only as far as it takes to show this chip whole, from
  /// whichever side it was cut on.
  void _scrollIntoView() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      for (final policy in const [
        ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      ]) {
        Scrollable.ensureVisible(context, alignmentPolicy: policy);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final suggestion = widget.suggestion;
    final selected = widget.selected;
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final muted = suggestion.offline;
    final rowHeight = autocompleteRowHeight(context);
    return Semantics(
      label: autocompleteSemanticLabel(suggestion),
      button: true,
      excludeSemantics: true,
      onTap: widget.onTap,
      selected: selected,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onHover: (_) => widget.onHover(),
        child: GestureDetector(
          // The whole row height takes the press, not only the drawn chip.
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: rowHeight),
            child: Center(
              widthFactor: 1,
              child: Container(
                constraints: BoxConstraints(
                  minHeight: rowHeight - 2 * _chipInset,
                ),
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s8),
                decoration: BoxDecoration(
                  // A fill, not a ring: focus never leaves the text field.
                  color: selected ? tokens.accentSoft : null,
                  border: Border.all(
                    color: selected ? tokens.accentSoft : tokens.borderSubtle,
                  ),
                  borderRadius: BorderRadius.circular(AppRadii.control),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: AppSpacing.s4,
                  children: [
                    AutocompleteLeading(suggestion),
                    ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxWidth: _maxLabelWidth,
                      ),
                      child: Text(
                        suggestion.shortLabel ?? suggestion.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.ui.copyWith(
                          color: muted
                              ? tokens.textDisabled
                              : tokens.textPrimary,
                        ),
                      ),
                    ),
                    if (widget.showDetail && suggestion.detail != null)
                      Text(
                        suggestion.detail!,
                        maxLines: 1,
                        style: AppText.code.copyWith(
                          fontSize: 11,
                          color: muted
                              ? tokens.textDisabled
                              : tokens.textSecondary,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
