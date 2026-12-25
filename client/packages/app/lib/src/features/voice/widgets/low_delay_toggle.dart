// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The low delay switch, under noise suppression in the microphone card.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../settings/widgets/settings_toggle_row.dart';
import '../providers/low_delay.dart';

class LowDelayToggle extends ConsumerWidget {
  const LowDelayToggle({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => SettingsToggleRow(
    label: 'Low delay',
    description: 'Others hear you sooner, with less noise removed.',
    value: ref.watch(lowDelayProvider),
    semanticLabel: 'Low delay',
    onChanged: (value) => ref.read(lowDelayProvider.notifier).set(value),
  );
}
