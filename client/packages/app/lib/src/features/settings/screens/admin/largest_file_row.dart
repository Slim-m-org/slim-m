// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The largest file a member can upload, on the Messages and files page and in
/// the first-run admin setup.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../../format.dart';
import '../../../../preset_options.dart';
import '../../../../providers/admin_providers.dart';
import '../../../../providers/providers.dart';
import '../../../../providers/server_info.dart';
import '../../widgets/optimistic_setting_row.dart';
import '../../widgets/settings_select_row.dart';

const _mib = 1024 * 1024;
const _gib = 1024 * _mib;

/// Limits offered, in bytes; those above the operator's ceiling are dropped.
const _attachmentLimitOptions = <(String, int)>[
  ('25 MB', 25 * _mib),
  ('100 MB', 100 * _mib),
  ('500 MB', 500 * _mib),
  ('1 GB', _gib),
  ('5 GB', 5 * _gib),
  ('10 GB', 10 * _gib),
];

/// The presets that fit under [serverMax], [current] included when it is none
/// of them, and the no-admin-limit choice (0) last.
List<(String, int)> attachmentLimitChoices({
  required int serverMax,
  required int? current,
}) {
  final presets = [
    for (final o in _attachmentLimitOptions)
      if (o.$2 <= serverMax) o,
  ];
  final withCurrent = current == null || current == 0
      ? presets
      : presetsIncluding(presets, current, formatByteSize);
  return [...withCurrent, ('Server maximum', 0)];
}

/// The operator's own ceiling still applies above whatever is chosen here.
class LargestFileRow extends ConsumerWidget {
  const LargestFileRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final serverMax =
        ref.watch(spaceAttachmentLimitProvider).valueOrNull?.serverMaxBytes ??
        0;
    return OptimisticSettingRow<api.SpaceAttachmentLimit, int>(
      source: spaceAttachmentLimitProvider,
      read: (served) => served.maxBytes,
      write: (container, _, maxBytes) async {
        await container.read(apiProvider).setSpaceAttachmentLimit(maxBytes);
        container.invalidate(serverInfoProvider);
      },
      whatFailed: 'change the largest file',
      loadError: 'Could not load the current limit.',
      loading: _row(null, const [], null),
      row: (maxBytes, onChanged) => _row(
        maxBytes,
        attachmentLimitChoices(serverMax: serverMax, current: maxBytes),
        onChanged,
      ),
    );
  }

  Widget _row(
    int? maxBytes,
    List<(String, int)> choices,
    ValueChanged<int>? onChanged,
  ) => SettingsSelectRow<int>(
    label: 'Largest file',
    value: maxBytes,
    unknownLabel: '',
    choices: [
      for (final (label, value) in choices)
        SettingsChoice(value: value, label: label),
    ],
    enabled: onChanged != null,
    onChanged: (next) => onChanged?.call(next),
  );
}
