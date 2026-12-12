// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Turning a trial account into a normal one by giving it a password.
///
/// `showAppSheet`, so a bottom sheet on a phone and a centred dialog on a
/// desktop (`docs/design/desktop-vs-mobile.md`, rule 4: a short task with a
/// submit). The caller owns the request; a refusal stays on screen as an
/// `AppErrorState` rather than closing the sheet.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' show InputLimits, kPasswordMinChars;
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/labeled_field.dart';
import 'sign_in_credential_fields.dart' show passwordRule;

/// What a caller does with the password, returning null on success or the
/// sentence to show if it failed.
typedef KeepTrialSubmit = Future<String?> Function(String password);

/// Opens the sheet. Resolves true once [onSubmit] reported success.
Future<bool?> showKeepTrialSheet(
  BuildContext context, {
  required KeepTrialSubmit onSubmit,
}) => showAppSheet<bool>(
  context,
  builder: (context) => _KeepTrialSheet(onSubmit: onSubmit),
);

class _KeepTrialSheet extends StatefulWidget {
  const _KeepTrialSheet({required this.onSubmit});

  final KeepTrialSubmit onSubmit;

  @override
  State<_KeepTrialSheet> createState() => _KeepTrialSheetState();
}

class _KeepTrialSheetState extends State<_KeepTrialSheet> {
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  bool get _mismatch =>
      _confirm.text.isNotEmpty && _confirm.text != _password.text;

  bool get _ready =>
      _password.text.runes.length >= kPasswordMinChars &&
      _confirm.text == _password.text;

  Future<void> _submit() async {
    if (!_ready || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final failure = await widget.onSubmit(_password.text);
    if (!mounted) return;
    if (failure == null) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _busy = false;
      _error = failure;
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.s16,
        0,
        AppSpacing.s16,
        AppSpacing.s16,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Keep this account',
              style: AppText.body.copyWith(
                color: tokens.textPrimary,
                fontWeight: AppWeights.semi,
              ),
            ),
            const SizedBox(height: AppSpacing.s4),
            Text(
              'A password makes it a normal account that stays.',
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
            const SizedBox(height: AppSpacing.s12),
            _field(
              label: 'Password',
              helper: passwordRule,
              controller: _password,
              autofocus: true,
            ),
            const SizedBox(height: AppSpacing.s8),
            _field(
              label: 'Repeat password',
              controller: _confirm,
              errorText: _mismatch ? 'The passwords do not match.' : null,
              last: true,
            ),
            if (_error case final error?) ...[
              const SizedBox(height: AppSpacing.s8),
              AppErrorState(
                message: error,
                onDismiss: () => setState(() => _error = null),
              ),
            ],
            const SizedBox(height: AppSpacing.s12),
            AppButton(
              label: _busy ? 'Saving...' : 'Keep account',
              full: true,
              disabled: _busy || !_ready,
              onPressed: _submit,
            ),
          ],
        ),
      ),
    );
  }

  Widget _field({
    required String label,
    required TextEditingController controller,
    String? helper,
    String? errorText,
    bool autofocus = false,
    bool last = false,
  }) => LabeledField(
    label: label,
    helper: helper,
    child: AppInput(
      controller: controller,
      maxLength: InputLimits.password,
      obscureText: true,
      autofocus: autofocus,
      enabled: !_busy,
      errorText: errorText,
      textInputAction: last ? TextInputAction.done : TextInputAction.next,
      autocorrect: false,
      autofillHints: const [AutofillHints.newPassword],
      semanticLabel: label,
      onChanged: (_) => setState(() {}),
      onSubmitted: (_) => last ? _submit() : null,
    ),
  );
}
