// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The status editor reached by tapping your own avatar in the sidebar
/// (`presence_menu.dart`'s `PresenceMenuButton`, backlog item 128): the same
/// free-text status line `status_text_row.dart`'s personal-settings row
/// edits, offered from where a person actually looks to change how they
/// present rather than only from Settings. `PATCH /me` (`SlimmApi.updateMe`).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
// Unprefixed extension methods need the declaring library imported - see api.dart's own `show` list comment.
import 'package:slimm_api/api.dart';
import 'package:slimm_design_system/design_system.dart';

import '../providers/member_presence.dart' show memberProfileOverridesProvider;
import '../../../providers/providers.dart';
import 'status_text_refusal.dart';
import '../../../widgets/run_guarded.dart';
import '../providers/member_actions.dart';
import '../providers/status_draft.dart';

/// Opens the sheet seeded with [current] (the caller's status as of the tap
/// that opened it); `showAppSheet` decides bottom sheet versus dialog.
Future<void> showStatusEditorSheet(BuildContext context, String current) async {
  final container = ProviderScope.containerOf(context, listen: false);
  await showAppSheet<void>(
    context,
    builder: (context) => _StatusEditorSheet(current: current),
  );
  container.read(statusDraftProvider.notifier).state = null;
}

class _StatusEditorSheet extends ConsumerStatefulWidget {
  const _StatusEditorSheet({required this.current});

  /// What the server held when the sheet was opened, trimmed. Seeds the
  /// field's controller once, at construction, the same one-shot seeding
  /// `edit_display_name_sheet.dart` uses for the same reason: nothing here
  /// needs to react to a value changing out from under an edit in progress,
  /// since the sheet closes on its own success.
  final String current;

  @override
  ConsumerState<_StatusEditorSheet> createState() => _StatusEditorSheetState();
}

class _StatusEditorSheetState extends ConsumerState<_StatusEditorSheet>
    with GuardedActionState<_StatusEditorSheet> {
  late final _controller = TextEditingController(
    text: statusFieldSeed(ref.read(statusDraftProvider), widget.current),
  );
  bool _saving = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  bool get _dirty => _controller.text.trim() != widget.current;
  bool get _valid => inputCharCount(_controller.text) <= InputLimits.statusText;
  bool get _canSave => !_saving && _dirty && _valid;
  bool get _canClear =>
      !_saving &&
      (_controller.text.trim().isNotEmpty || widget.current.isNotEmpty);

  /// Applies [text] and pops the sheet on success; a refusal leaves it open
  /// with [actionError] rendered inline, the same as every other guarded
  /// write in this app, rather than closing over a change that never landed.
  Future<bool> _apply(String text) async {
    setState(() => _saving = true);
    final container = ProviderScope.containerOf(context, listen: false);
    final ok = await guard(
      whatFailed: 'update your status',
      action: () async {
        final profile = await container
            .read(memberActionsProvider)
            .updateMe(statusText: text);
        container.read(statusDraftProvider.notifier).state = null;
        container.invalidate(meProvider);
        container
            .read(memberProfileOverridesProvider.notifier)
            .applyKnown(profile);
      },
    );
    if (!mounted) return ok;
    setState(() => _saving = false);
    if (ok) dismissAppSheet<void>(context);
    return ok;
  }

  Future<void> _save() async {
    final text = _controller.text.trim();
    final refusal = statusTextRefusal(text);
    if (refusal != null) {
      setActionError(refusal);
      return;
    }
    await _apply(text);
  }

  Future<void> _clear() async {
    final previous = _controller.text;
    _controller.clear();
    final ok = await _apply('');
    if (!ok && mounted) _controller.text = previous;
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
            const AppSheetHeader(
              'Set a status',
              padding: EdgeInsets.only(bottom: AppSpacing.s12),
            ),
            AppInput(
              counterMax: InputLimits.statusText,
              controller: _controller,
              placeholder: 'What are you up to?',
              autofocus: true,
              onChanged: (value) {
                ref.read(statusDraftProvider.notifier).state = (
                  over: widget.current,
                  text: value,
                );
                setState(() {});
              },
              onSubmitted: (_) {
                if (_canSave) unawaited(_save());
              },
              semanticLabel: 'Status text',
            ),
            if (actionError != null) ...[
              const SizedBox(height: AppSpacing.s8),
              AppErrorState(message: actionError!, onDismiss: clearActionError),
            ],
            const SizedBox(height: AppSpacing.s12),
            Row(
              children: [
                Expanded(
                  child: AppButton(
                    label: 'Clear',
                    variant: AppButtonVariant.ghost,
                    disabled: !_canClear,
                    onPressed: _clear,
                  ),
                ),
                const SizedBox(width: AppSpacing.s8),
                Expanded(
                  child: AppButton(
                    label: _saving ? 'Saving...' : 'Save',
                    variant: AppButtonVariant.primary,
                    disabled: !_canSave,
                    onPressed: _save,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
