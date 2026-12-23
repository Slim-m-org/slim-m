// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The sheet personal settings' own header opens: renaming the caller's
/// display name. `PATCH /me` (`SlimmApi.updateMe`).
///
/// Length is checked here so the button disables before a doomed request
/// goes out; the character rule (no control or text-direction characters) is
/// not re-checked client-side at all, deliberately. `validate_label`
/// (`crates/slimm-server/src/http/auth.rs`) exists because a name that can
/// spoof how it renders is a safety problem, and a client-side sanitiser
/// that silently stripped those characters would launder exactly the input
/// that check exists to refuse. A rejection is shown honestly instead, via
/// [describeApiFailure].
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../api_failure.dart';
import '../../../providers/providers.dart';
import '../providers/member_actions.dart';

Future<void> showEditDisplayNameSheet(BuildContext context, String current) {
  return showAppSheet<void>(
    context,
    builder: (context) => _EditDisplayNameSheet(current: current),
  );
}

class _EditDisplayNameSheet extends ConsumerStatefulWidget {
  const _EditDisplayNameSheet({required this.current});

  final String current;

  @override
  ConsumerState<_EditDisplayNameSheet> createState() =>
      _EditDisplayNameSheetState();
}

class _EditDisplayNameSheetState extends ConsumerState<_EditDisplayNameSheet> {
  late final _name = TextEditingController(text: widget.current);
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  bool get _dirty => _name.text.trim() != widget.current;

  int get _length => inputCharCount(_name.text);

  bool get _nameValid => _length > 0 && _length <= api.InputLimits.name;

  bool get _canSave => !_saving && _dirty && _nameValid;

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    final container = ProviderScope.containerOf(context, listen: false);
    try {
      await container
          .read(memberActionsProvider)
          .updateMe(displayName: _name.text.trim());
      // updateMe returns a UserProfile, not the Me shape meProvider holds, so refetch rather than merge.
      container.invalidate(meProvider);
      if (mounted) dismissAppSheet<void>(context);
    } on api.ApiException catch (e, stack) {
      api.reportFailure(api.LogTag.ui, 'save the display name', e, stack);
      if (mounted) {
        setState(() => _error = describeApiFailure('save your name', e));
      }
    } finally {
      // Any escape, not just ApiException, must not wedge "Saving..." on.
      if (mounted) setState(() => _saving = false);
    }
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
              'Edit display name',
              style: AppText.body.copyWith(
                color: tokens.textPrimary,
                fontWeight: AppWeights.semi,
              ),
            ),
            const SizedBox(height: AppSpacing.s12),
            AppInput(
              counterMax: api.InputLimits.name,
              controller: _name,
              placeholder: 'Display name',
              autofocus: true,
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) {
                if (_canSave) unawaited(_save());
              },
              semanticLabel: 'Display name',
            ),
            if (_error != null) ...[
              const SizedBox(height: AppSpacing.s8),
              AppErrorState(message: _error!),
            ],
            const SizedBox(height: AppSpacing.s12),
            AppButton(
              label: _saving ? 'Saving...' : 'Save name',
              variant: AppButtonVariant.primary,
              full: true,
              disabled: !_canSave,
              onPressed: _save,
            ),
          ],
        ),
      ),
    );
  }
}
