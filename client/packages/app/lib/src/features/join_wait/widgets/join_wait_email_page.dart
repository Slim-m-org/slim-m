// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Proving an email address: the address, then the code sent to it.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show JoinEmailStep;
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/labeled_field.dart';
import '../../../widgets/run_guarded.dart';
import '../providers/join_wait_controller.dart';
import 'join_wait_frame.dart';

const _codeLength = 6;

class JoinWaitEmailPage extends ConsumerStatefulWidget {
  const JoinWaitEmailPage({
    super.key,
    required this.place,
    required this.email,
  });

  final JoinWaitPlace place;
  final JoinEmailStep? email;

  @override
  ConsumerState<JoinWaitEmailPage> createState() => _JoinWaitEmailPageState();
}

class _JoinWaitEmailPageState extends ConsumerState<JoinWaitEmailPage>
    with GuardedActionState<JoinWaitEmailPage> {
  final _address = TextEditingController();
  final _code = TextEditingController();
  late bool _asksCode = widget.email?.codeSent ?? false;
  bool _isBusy = false;

  /// What is wrong with the field, before anything is sent.
  String? _problem;

  @override
  void dispose() {
    _address.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _run(String whatFailed, Future<void> Function() action) async {
    if (_isBusy) return;
    clearActionError();
    setState(() => _isBusy = true);
    await guard(whatFailed: whatFailed, action: action);
    if (mounted) setState(() => _isBusy = false);
  }

  Future<void> _send() => _run('send the code', () async {
    await ref
        .read(joinWaitProvider.notifier)
        .sendEmailCode(_address.text.trim());
    if (!mounted) return;
    _code.clear();
    setState(() => _asksCode = true);
  });

  Future<void> _confirm() => _run(
    'confirm the address',
    () => ref.read(joinWaitProvider.notifier).confirmEmailCode(_code.text),
  );

  String? get _whatIsMissing {
    if (_asksCode) {
      return _code.text.length == _codeLength ? null : 'Enter all six digits.';
    }
    return _address.text.contains('@') ? null : 'Enter an email address.';
  }

  void _continue() {
    final problem = _whatIsMissing;
    if (problem != null) return setState(() => _problem = problem);
    unawaited(_asksCode ? _confirm() : _send());
  }

  void _clearProblem() {
    if (_problem != null) setState(() => _problem = null);
  }

  void _back() {
    clearActionError();
    setState(() {
      _asksCode = false;
      _problem = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    const title = 'Confirm your email address';
    if (!(widget.email?.available ?? false)) {
      return JoinWaitFrame(
        place: widget.place,
        title: title,
        subtitle:
            'Emails cannot be sent right now. Somebody can still let you in.',
      );
    }
    return JoinWaitFrame(
      place: widget.place,
      title: title,
      subtitle: _asksCode
          ? 'If this address can be used here, a code is on its way.'
          : 'Enter your email address and we send you a code.',
      continueLabel: _asksCode ? 'Confirm' : 'Send code',
      isBusy: _isBusy,
      error: actionError,
      onContinue: _continue,
      onBack: _asksCode ? _back : null,
      body: _asksCode
          ? LabeledField(
              key: const ValueKey('code'),
              label: 'Code from the email',
              child: AppInput(
                controller: _code,
                autofocus: true,
                mono: true,
                keyboardType: TextInputType.number,
                autofillHints: const [AutofillHints.oneTimeCode],
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(_codeLength),
                ],
                errorText: _problem,
                semanticLabel: 'Code from the email',
                onChanged: (_) => _clearProblem(),
                onSubmitted: (_) => _continue(),
              ),
            )
          : LabeledField(
              key: const ValueKey('address'),
              label: 'Email address',
              child: AppInput(
                controller: _address,
                placeholder: 'you@example.com',
                autofocus: true,
                autocorrect: false,
                keyboardType: TextInputType.emailAddress,
                autofillHints: const [AutofillHints.email],
                errorText: _problem,
                semanticLabel: 'Email address',
                onChanged: (_) => _clearProblem(),
                onSubmitted: (_) => _continue(),
              ),
            ),
    );
  }
}
