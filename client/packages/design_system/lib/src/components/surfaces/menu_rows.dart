// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The rows an [AppMenu] holds besides a plain item: an on/off switch row, a
/// labelled segmented choice, the current value a submenu row shows, and the
/// inset that lines a control up with the row icons above and below it.
library;

import 'package:flutter/material.dart';

import '../../app_metrics.dart';
import '../../app_tokens.dart';
import '../../app_typography.dart';
import '../forms/segmented_control.dart';
import '../forms/toggle.dart';
import 'default_mark.dart';
import 'menu.dart';

/// The horizontal inset every menu row uses, so a control sits on the icons' left edge.
const double kMenuContentInset = 10;

/// [child] inset to the menu's content edges, for a control that is not a row.
class AppMenuControl extends StatelessWidget {
  const AppMenuControl({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: kMenuContentInset,
          vertical: AppSpacing.s4,
        ),
        child: child,
      );
}

/// The current choice, drawn secondary at the end of a submenu row.
///
/// A name too long for [maxWidth] is cut in the middle, because device names differ at the end.
class AppMenuValue extends StatelessWidget {
  const AppMenuValue(this.text, {super.key, this.maxWidth = 120});

  final String text;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    // Measured in the font it is drawn in, or a short name is cut with room to spare.
    final style = DefaultTextStyle.of(context)
        .style
        .merge(AppText.caption.copyWith(color: tokens.textSecondary));
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: Semantics(
        label: text,
        child: ExcludeSemantics(
          child: Text(
            _fitMiddle(
              text,
              style,
              maxWidth,
              Directionality.of(context),
              MediaQuery.textScalerOf(context),
            ),
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.clip,
            style: style,
          ),
        ),
      ),
    );
  }
}

const _ellipsis = '\u2026';

/// [text] with its middle replaced by an ellipsis until it fits [maxWidth], keeping more of the end than the start.
String _fitMiddle(
  String text,
  TextStyle style,
  double maxWidth,
  TextDirection direction,
  TextScaler scaler,
) {
  final painter = TextPainter(
    textDirection: direction,
    textScaler: scaler,
    maxLines: 1,
  );
  bool fits(String candidate) {
    painter.text = TextSpan(text: candidate, style: style);
    painter.layout();
    return painter.width <= maxWidth;
  }

  if (fits(text)) return text;
  final glyphs = text.characters;
  var kept = glyphs.length - 1;
  while (kept > 1) {
    final tail = (kept * 0.6).ceil();
    final head = kept - tail;
    final candidate =
        '${glyphs.take(head).toString().trimRight()}$_ellipsis${glyphs.takeLast(tail).toString().trimLeft()}';
    if (fits(candidate)) {
      painter.dispose();
      return candidate;
    }
    kept--;
  }
  painter.dispose();
  return _ellipsis;
}

/// An on/off setting: the label at the left edge, the switch at the right, the whole row a tap target.
class AppMenuSwitchRow extends StatelessWidget {
  const AppMenuSwitchRow({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final bool value;

  /// Null greys the row out, for a switch something else has taken over.
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => MergeSemantics(
        child: Semantics(
          toggled: value,
          child: AppMenuItem(
            label: label,
            onTap: onChanged == null ? null : () => onChanged!(!value),
            trailing: ExcludeFocus(
              child: ExcludeSemantics(
                child: IgnorePointer(
                  child: AppToggle(
                    value: value,
                    onChanged: onChanged == null ? null : (_) {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
}

/// A one-of choice: a small [label] over a segmented control that spans the menu.
class AppMenuSegmentedRow extends StatelessWidget {
  const AppMenuSegmentedRow({
    super.key,
    required this.label,
    required this.options,
    required this.selectedIndex,
    required this.onSelected,
  });

  final String label;
  final List<AppSegmentedOption> options;
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  /// The default's name while another choice is selected, to find the way back.
  String? get _otherDefault {
    final index = options.indexWhere((o) => o.isDefault);
    return index < 0 || index == selectedIndex ? null : options[index].label;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: kMenuContentInset,
        vertical: AppSpacing.s4,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: AppSpacing.s4,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            spacing: AppSpacing.s8,
            children: [
              Expanded(
                child: Text(
                  label,
                  style: AppText.caption.copyWith(color: tokens.textSecondary),
                ),
              ),
              if (_otherDefault case final name?)
                // Said by the segment itself, see [defaultChoiceSemantics].
                ExcludeSemantics(
                  child: Text(
                    '$kDefaultMarkWord: $name',
                    style: AppText.micro.copyWith(color: tokens.textSecondary),
                  ),
                ),
            ],
          ),
          AppSegmentedControl.fill(
            options: options,
            selectedIndex: selectedIndex,
            onSegmentSelected: onSelected,
            semanticLabel: label,
          ),
        ],
      ),
    );
  }
}
