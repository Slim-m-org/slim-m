// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The answer to the data key alert: the checksum of the exported copy, under the alert's row.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../api_failure.dart';
import '../../settings/widgets/settings_field.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/admin_alerts.dart';

/// The server settles only the copy it was shown, so only this alert is answered here.
bool asksForDataKeyChecksum(api.AdminAlert alert) =>
    alert.kind == 'data_key' && alert.subject == 'volume' && alert.isOpen;

class DataKeyConfirm extends ConsumerStatefulWidget {
  const DataKeyConfirm({super.key});

  @override
  ConsumerState<DataKeyConfirm> createState() => _DataKeyConfirmState();
}

class _DataKeyConfirmState extends ConsumerState<DataKeyConfirm> {
  final _checksum = TextEditingController();
  bool _busy = false;
  String? _refused;
  String? _failure;

  @override
  void dispose() {
    _checksum.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final typed = _checksum.text.trim();
    if (_busy || typed.isEmpty) return;
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() {
      _busy = true;
      _refused = null;
      _failure = null;
    });
    String? refused;
    String? failure;
    try {
      await confirmDataKeyChecksum(container, typed);
    } on api.BadRequestException catch (error) {
      refused = sentenceCase(error.message);
    } on api.ApiException catch (error, stack) {
      failure = reportFailureSentence(
        api.LogTag.ui,
        'check the checksum',
        error,
        stack,
      );
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _refused = refused;
      _failure = failure;
    });
  }

  @override
  Widget build(BuildContext context) => SettingsCardBlock(
    gap: AppSpacing.s12,
    children: [
      SettingsField(
        key: const Key('data-key-checksum'),
        label: 'Checksum',
        helper: _refused == null
            ? 'Printed by export-data-key on the server.'
            : null,
        child: AppInput(
          controller: _checksum,
          placeholder: 'a1b2-c3d4',
          mono: true,
          autocorrect: false,
          semanticLabel: 'Data key checksum',
          errorText: _refused,
          onChanged: (_) => setState(() => _refused = null),
          onSubmitted: (_) => unawaited(_submit()),
        ),
      ),
      if (_failure case final failure?)
        AppErrorState(
          key: const Key('data-key-confirm-error'),
          message: failure,
          onDismiss: () => setState(() => _failure = null),
        ),
      Align(
        alignment: Alignment.centerRight,
        child: AppButton(
          key: const Key('data-key-confirm'),
          label: 'Confirm',
          variant: AppButtonVariant.primary,
          busy: _busy,
          disabled: _checksum.text.trim().isEmpty,
          onPressed: () => unawaited(_submit()),
        ),
      ),
    ],
  );
}
