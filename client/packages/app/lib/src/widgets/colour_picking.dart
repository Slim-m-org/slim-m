// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The only way the app opens the colour picker, so that every one of them
/// offers the recent colours and keeps what was picked.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../providers/recent_colours.dart';
import 'anchored_popover_or_sheet.dart';

/// A kept answer: a [colour], or the label of the choice taken instead of one.
typedef PickedColour = ({Color? colour, String? choice});

/// Something that can be picked instead of a colour.
typedef ColourChoice = ({
  String label,
  String semanticLabel,
  String? tooltip,
  bool selected,
});

/// Opens the picker on [initial]; null means it was cancelled.
///
/// [anchored] hangs it beside the control [context] belongs to on a wide window,
/// else it is a small dialog. A compact window gets a sheet either way.
Future<PickedColour?> pickAppColour(
  BuildContext context, {
  required Color initial,
  required String label,
  String? title,
  String? caption,
  bool anchored = true,
  List<ColourChoice> choices = const [],
  ValueChanged<Color>? onChanged,
  ColourPickerExtraBuilder? extraBuilder,
}) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final recents = container.read(recentColoursProvider.notifier);
  final colours = _shown(container.read(recentColoursProvider));

  Widget surface(BuildContext surface, {required bool popover}) {
    void done(Color? colour, String? choice) =>
        Navigator.of(surface).pop((colour: colour, choice: choice));
    final picker = AppColourPicker(
      initial: initial,
      recentColours: colours,
      choices: [
        for (final choice in choices)
          ColourPickerChoice(
            label: choice.label,
            semanticLabel: choice.semanticLabel,
            tooltip: choice.tooltip,
            selected: choice.selected,
            onTap: () => done(null, choice.label),
          ),
      ],
      onChanged: onChanged,
      extraBuilder: extraBuilder,
      onSave: (colour) => done(colour, null),
      onCancel: () => Navigator.of(surface).pop(),
    );
    return _Surface(
      label: title ?? label,
      title: title,
      caption: caption,
      popover: popover,
      child: picker,
    );
  }

  final picked = anchored
      ? await showAnchoredPopoverOrSheet<PickedColour>(
          context,
          popoverBuilder: (context) => surface(context, popover: true),
          sheetBuilder: (context) => surface(context, popover: false),
        )
      : await showAppSheet<PickedColour>(
          context,
          maxWidth: kColourPickerWidth,
          builder: (context) => surface(context, popover: false),
        );
  if (picked?.colour case final colour?) {
    unawaited(recents.remember(hexOfColour(colour)));
  }
  return picked;
}

/// The picker laid into a page, for an editor wide enough to keep it beside what it changes.
class AppColourPickerInline extends ConsumerWidget {
  const AppColourPickerInline({
    super.key,
    required this.initial,
    required this.onSave,
    required this.onCancel,
    this.onChanged,
    this.extraBuilder,
  });

  final Color initial;
  final ValueChanged<Color> onSave;
  final VoidCallback onCancel;
  final ValueChanged<Color>? onChanged;
  final ColourPickerExtraBuilder? extraBuilder;

  @override
  Widget build(BuildContext context, WidgetRef ref) => AppColourPicker(
    beside: true,
    initial: initial,
    recentColours: _shown(ref.watch(recentColoursProvider)),
    confirmVariant: AppButtonVariant.secondary,
    onChanged: onChanged,
    extraBuilder: extraBuilder,
    onSave: (colour) {
      unawaited(
        ref.read(recentColoursProvider.notifier).remember(hexOfColour(colour)),
      );
      onSave(colour);
    },
    onCancel: onCancel,
  );
}

List<Color> _shown(List<String> hexes) => [
  for (final hex in hexes.take(pickerRecentColours)) ?colourFromHexText(hex),
];

class _Surface extends StatelessWidget {
  const _Surface({
    required this.label,
    required this.title,
    required this.caption,
    required this.popover,
    required this.child,
  });

  final String label;
  final String? title;
  final String? caption;
  final bool popover;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title case final title?)
          AppSheetHeader(
            title,
            caption: caption,
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.s12,
              0,
              AppSpacing.s12,
              AppSpacing.s8,
            ),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s8),
          child: child,
        ),
      ],
    );
    final named = Semantics(
      scopesRoute: true,
      namesRoute: true,
      explicitChildNodes: true,
      label: label,
      child: body,
    );
    if (!popover) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.s4,
          AppSpacing.s4,
          AppSpacing.s4,
          AppSpacing.s12,
        ),
        child: named,
      );
    }
    return FocusScope(
      autofocus: true,
      child: AppMenu(
        width: kColourPickerWidth,
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.s8),
        children: [named],
      ),
    );
  }
}
