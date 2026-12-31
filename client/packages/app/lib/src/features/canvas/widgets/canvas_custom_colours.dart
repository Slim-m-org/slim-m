// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The canvas's one colour row: the named colours, the custom colours picked
/// most recently standing in for the trailing ones, and the picker at its end.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../../widgets/control_swatch_row.dart';
import '../providers/canvas_pen_style.dart';
import '../../../providers/recent_colours.dart';
import '../../../widgets/colour_picking.dart';

/// The six named pen colours, [selectedKey] marked, each handing its key to [onChoose].
List<ControlSwatch> canvasPenColourSwatches({
  required String selectedKey,
  required ValueChanged<String> onChoose,
  Set<String> without = const {},
}) => [
  for (final choice in canvasPenColors)
    if (!without.contains(choice.key))
      ControlSwatch(
        label: choice.label,
        color: choice.color,
        selected: selectedKey == choice.key,
        onSelected: () => onChoose(choice.key),
      ),
];

/// [defaults] with the newest custom colours in place of its last entries,
/// then the picker, so the row keeps one length however many are remembered.
///
/// The first default always stays, and so does the selected one: the entry
/// before it gives way instead. A custom colour hands its `#rrggbb` key to
/// [onChoose], and [selectedKey] marks the one in use.
List<ControlSwatch> canvasColourRow({
  required BuildContext context,
  required WidgetRef ref,
  required List<ControlSwatch> defaults,
  required String selectedKey,
  required ValueChanged<String> onChoose,
  Color? plainColour,
}) {
  final recent = ref.watch(recentColoursProvider);
  final keptSelected = defaults.indexWhere((s) => s.selected) > 0 ? 1 : 0;
  final replaced = math.min(recent.length, defaults.length - 1 - keptSelected);
  return [
    ..._withoutTrailing(defaults, replaced),
    for (final hex in recent.take(replaced))
      ControlSwatch(
        label: 'Custom $hex',
        selected: selectedKey == hex,
        color: parseCanvasHexColor(hex),
        onSelected: () => onChoose(hex),
      ),
    _picker(context, selectedKey, onChoose, plainColour),
  ];
}

/// [defaults] less its last [count] entries other than the first and the selected one.
List<ControlSwatch> _withoutTrailing(List<ControlSwatch> defaults, int count) {
  final kept = [...defaults];
  var left = count;
  for (var i = kept.length - 1; i > 0 && left > 0; i--) {
    if (kept[i].selected) continue;
    kept.removeAt(i);
    left--;
  }
  return kept;
}

ControlSwatch _picker(
  BuildContext context,
  String selectedKey,
  ValueChanged<String> onChoose,
  Color? plainColour,
) => ControlSwatch(
  label: 'Custom colour',
  selected: false,
  mark: const Icon(AppIcons.appearance, size: AppSizes.icon20),
  onSelected: () async {
    final current = resolveCanvasInk(
      canvasPenInkByKey,
      selectedKey,
      plainColour ?? AppCanvasColors.annotation,
    );
    final picked = await pickAppColour(
      context,
      initial: current,
      label: 'Custom colour',
      anchored: false,
    );
    final colour = picked?.colour;
    if (colour == null) return;
    onChoose(canvasHexOf(colour));
  },
);
