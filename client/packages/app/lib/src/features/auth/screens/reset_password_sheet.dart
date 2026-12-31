// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The locked-out person's half of account recovery: spending a one-time code
/// an admin issued (`POST /auth/reset`, `SlimmApi.resetPassword`).
///
/// Unauthenticated on purpose, and that is the whole point of the flow: the
/// person using this cannot sign in, so there is no session to hang the call
/// off. It talks to the server through [probeApiProvider], the same seam
/// sign-in's own probe and the invite dialog use, because the address in the
/// field is exactly as untrusted here as it is there.
///
/// It deliberately says nothing about *why* a code was refused. The server
/// answers unknown, expired and already-spent identically so live codes
/// cannot be mined, and naming the reason here would undo that from the
/// client side - the same reasoning `invite_dialog.dart` records for
/// invite codes.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../api_failure.dart';
import '../../../providers/providers.dart';
import '../../../server_scheme_policy.dart';
import '../../../widgets/labeled_field.dart';
import '../widgets/server_identity_confirmation.dart';
import '../widgets/sign_in_credential_fields.dart' show passwordRule;
import 'sign_in_wording.dart' show unnamedSpace;

/// What came of the reset window: the new password once one was set, null when the person backed out.
typedef ResetOutcome = ({String? password});

/// Validates [target], confirms the server's identity, then opens the sheet.
///
/// Returns null when the address itself is unusable, so the caller can put
/// that error on its own address field. A pinned server that never answers
/// throws the [api.ApiException] the probe raised, as sign-in's connect does.
///
/// The identity check is the point of this wrapper. Sign-in runs
/// [confirmServerIdentity] before it sends a password, and a reset sends a
/// one-time code *and* a new password, so skipping it here would have made
/// recovery the softest door onto the same account.
Future<ResetOutcome?> startAccountRecovery(
  BuildContext context,
  WidgetRef ref,
  Uri? target, {
  String space = unnamedSpace,
  String? code,
}) async {
  if (target == null || requireSecureScheme(target) != null) return null;
  final trusted = await confirmServerIdentity(
    context,
    ref,
    target,
    requireSlimServer: true,
  );
  if (!trusted || !context.mounted) return (password: null);
  return (
    password: await showResetPasswordSheet(
      context,
      target,
      space: space,
      code: code,
    ),
  );
}

/// Opens the redeem sheet against [server]. Returns the password that was set,
/// for the sign-in form to hold in memory, or null when none was.
/// With [code], from a link, only the password is asked.
Future<String?> showResetPasswordSheet(
  BuildContext context,
  Uri server, {
  String space = unnamedSpace,
  String? code,
}) => showAppSheet<String>(
  context,
  builder: (context) =>
      _ResetPasswordSheet(server: server, space: space, code: code),
);

/// Which part of the sheet a failure is about; [form] for one neither field owns.
enum _ResetField { code, password, form }

/// Where the server's 400 belongs, by the thing it names first, as sign-in reads its own.
_ResetField _badRequestField(String message) {
  final lower = message.trimLeft().toLowerCase();
  if (lower.startsWith('that reset code')) return _ResetField.code;
  if (lower.startsWith('password')) return _ResetField.password;
  return _ResetField.form;
}

class _ResetPasswordSheet extends ConsumerStatefulWidget {
  const _ResetPasswordSheet({
    required this.server,
    required this.space,
    this.code,
  });

  final Uri server;
  final String space;
  final String? code;

  @override
  ConsumerState<_ResetPasswordSheet> createState() =>
      _ResetPasswordSheetState();
}

class _ResetPasswordSheetState extends ConsumerState<_ResetPasswordSheet> {
  late final _code = TextEditingController(text: widget.code);
  late final _isFromLink = widget.code != null;
  final _password = TextEditingController();
  bool _busy = false;
  ({_ResetField field, String message})? _error;

  String? _errorOn(_ResetField field) =>
      _error?.field == field ? _error?.message : null;

  void _fail(_ResetField field, String message) =>
      setState(() => _error = (field: field, message: message));

  /// Typing into a field answers that field's own error.
  void _edited(_ResetField field) => setState(() {
    if (_error?.field == field) _error = null;
  });

  @override
  void dispose() {
    _code.dispose();
    _password.dispose();
    super.dispose();
  }

  /// Checked here as well as on the server so the rule is visible before a
  /// round trip spends the code, which is the one thing that cannot be undone.
  bool get _passwordLongEnough =>
      _password.text.runes.length >= api.kPasswordMinChars;

  Future<void> _submit() async {
    if (_code.text.trim().isEmpty) {
      return _fail(_ResetField.code, 'Enter the code your admin gave you.');
    }
    if (!_passwordLongEnough) {
      return _fail(
        _ResetField.password,
        'Choose a password of at least ${api.kPasswordMinChars} characters.',
      );
    }
    setState(() {
      _busy = true;
      _error = null;
    });

    final client = ref.read(probeApiProvider)(widget.server);
    try {
      await client.resetPassword(
        code: _code.text.trim(),
        newPassword: _password.text,
      );
      if (mounted) dismissAppSheet(context, _password.text);
    } on api.ApiException catch (e, stack) {
      api.reportFailure(api.LogTag.auth, 'reset the password', e, stack);
      if (!mounted) return;
      switch (e) {
        case api.TransportException():
          _fail(
            _ResetField.form,
            'Could not reach this Space. Your new password may already be '
            'set, so try signing in with it.',
          );
        case api.BadRequestException(:final message):
          final field = _badRequestField(message);
          _fail(
            // A link has no field for its code.
            _isFromLink && field == _ResetField.code ? _ResetField.form : field,
            sentenceCase(message),
          );
        default:
          _fail(_ResetField.form, describeApiFailure('reset the password', e));
      }
    } finally {
      client.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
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
            AppSheetHeader(
              _isFromLink ? 'Choose a new password' : 'Reset your password',
              caption: _isFromLink
                  ? 'This signs you out on all devices.'
                  : 'Ask an admin of ${widget.space} for a reset code.',
              padding: const EdgeInsets.only(bottom: AppSpacing.s16),
            ),
            if (!_isFromLink) ...[
              LabeledField(
                label: 'Reset code',
                child: AppInput(
                  controller: _code,
                  mono: true,
                  autocorrect: false,
                  semanticLabel: 'Reset code',
                  errorText: _errorOn(_ResetField.code),
                  textInputAction: TextInputAction.next,
                  onChanged: (_) => _edited(_ResetField.code),
                ),
              ),
              const SizedBox(height: AppSpacing.s16),
            ],
            LabeledField(
              label: 'New password',
              helper: passwordRule,
              child: AppInput(
                autofocus: _isFromLink,
                maxLength: api.InputLimits.password,
                controller: _password,
                obscureText: true,
                autofillHints: const [AutofillHints.newPassword],
                semanticLabel: 'New password',
                errorText: _errorOn(_ResetField.password),
                textInputAction: TextInputAction.done,
                onChanged: (_) => _edited(_ResetField.password),
                onSubmitted: (_) => _busy ? null : _submit(),
              ),
            ),
            if (_errorOn(_ResetField.form) case final error?) ...[
              const SizedBox(height: AppSpacing.s16),
              AppErrorState(message: error),
            ],
            const SizedBox(height: AppSpacing.s16),
            if (!_isFromLink) ...[
              Text(
                'This signs you out on your other devices.',
                style: AppText.caption.copyWith(
                  color: Theme.of(
                    context,
                  ).extension<AppTokens>()!.textSecondary,
                ),
              ),
              const SizedBox(height: AppSpacing.s8),
            ],
            AppButton(
              label: _busy ? 'Setting password...' : 'Set new password',
              variant: AppButtonVariant.primary,
              size: AppButtonSize.lg,
              full: true,
              busy: _busy,
              onPressed: _submit,
            ),
          ],
        ),
      ),
    );
  }
}
