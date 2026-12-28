// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one confirmation sheet: a title, what happens, and a way out beside
/// the choice. Every yes-or-no question in the app asks through it.
///
/// Routed through [showAppSheet] rather than a bare `AlertDialog`, so it gets
/// the same border-first card, radius and phone/desktop split every other
/// modal in the app already has - a raw `AlertDialog` draws Material's own
/// 28dp-radius, shadowed card, which reads as a different app mid-flow.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

/// The shared confirmation copy for deleting a message, used identically by
/// `message_action_handlers.dart` (a message's own actions menu) and
/// `report_card_actions.dart` (a moderator deleting a reported message) - one
/// constant rather than two call sites hand-typing the same words, so an
/// edit to one cannot leave the other one word off without changing both.
const String deleteMessageConfirmTitle = 'Delete message?';
const String deleteMessageConfirmMessage =
    'This removes it for everyone in the channel. This cannot be undone.';

/// Asks before a destructive, hard-to-undo action. [message] must state what
/// happens, not just ask "are you sure?".
Future<bool> confirmDangerousAction(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  String cancelLabel = 'Cancel',
}) => confirmChoice(
  context,
  title: title,
  message: message,
  confirmLabel: confirmLabel,
  cancelLabel: cancelLabel,
  confirmVariant: AppButtonVariant.danger,
);

/// [confirmDangerousAction] with room to say why, for the audit log. The trimmed
/// reason, empty when none was given, or null when the person backed out.
Future<String?> confirmDangerousActionWithReason(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  String? fieldNote,
}) async {
  var reason = '';
  final answer = await showAppSheet<ConfirmAnswer>(
    context,
    builder: (context) => _ConfirmSheet(
      title: title,
      message: message,
      confirm: (label: confirmLabel, key: null),
      cancel: (label: 'Cancel', key: null),
      confirmVariant: AppButtonVariant.danger,
      field: _ReasonField(
        note: fieldNote,
        onChanged: (value) => reason = value,
      ),
    ),
  );
  return answer == ConfirmAnswer.confirm ? reason.trim() : null;
}

/// [confirmDangerousAction] with [field] above the buttons, for a choice that belongs to it.
Future<bool> confirmDangerousActionWithField(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  required Widget? field,
}) async {
  final answer = await showAppSheet<ConfirmAnswer>(
    context,
    builder: (context) => _ConfirmSheet(
      title: title,
      message: message,
      confirm: (label: confirmLabel, key: null),
      cancel: (label: 'Cancel', key: null),
      confirmVariant: AppButtonVariant.danger,
      field: field,
    ),
  );
  return answer == ConfirmAnswer.confirm;
}

enum ConfirmAnswer { confirm, other, cancel }

/// What a question says right now, for one whose facts can change while it is open.
typedef ConfirmLive =
    ({String message, String? otherLabel, bool canConfirm}) Function(
      WidgetRef ref,
    );

/// [confirmDangerousAction] with a gentler way to the same end above the two buttons, when [live] names one.
Future<ConfirmAnswer> confirmDangerousActionOr(
  BuildContext context, {
  required String title,
  required String confirmLabel,
  required ConfirmLive live,
}) async {
  final answer = await showAppSheet<ConfirmAnswer>(
    context,
    builder: (context) => Consumer(
      builder: (context, ref, _) {
        final now = live(ref);
        return _ConfirmSheet(
          title: title,
          message: now.message,
          confirm: now.canConfirm ? (label: confirmLabel, key: null) : null,
          cancel: (label: now.canConfirm ? 'Cancel' : 'Close', key: null),
          confirmVariant: AppButtonVariant.danger,
          otherLabel: now.otherLabel,
        );
      },
    ),
  );
  return answer ?? ConfirmAnswer.cancel;
}

/// True when the person picks [confirmLabel]; false when they pick
/// [cancelLabel] or close the sheet.
///
/// [cancelLabel] names the way out where "Cancel" is vaguer than the choice
/// deserves. A destructive choice goes through [confirmDangerousAction].
Future<bool> confirmChoice(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  String cancelLabel = 'Cancel',
  AppButtonVariant confirmVariant = AppButtonVariant.primary,
  bool cancelIsDefault = false,
  Key? confirmKey,
  Key? cancelKey,
}) async {
  final answer = await showAppSheet<ConfirmAnswer>(
    context,
    builder: (context) => _ConfirmSheet(
      title: title,
      message: message,
      confirm: (label: confirmLabel, key: confirmKey),
      cancel: (label: cancelLabel, key: cancelKey),
      confirmVariant: confirmVariant,
      cancelIsDefault: cancelIsDefault,
    ),
  );
  return answer == ConfirmAnswer.confirm;
}

typedef _Choice = ({String label, Key? key});

class _ReasonField extends StatelessWidget {
  const _ReasonField({required this.note, required this.onChanged});

  /// Who else gets to read what is typed, where that is not obvious.
  final String? note;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppInput(
          placeholder: 'Reason (optional)',
          semanticLabel: 'Reason, optional',
          inputFormatters: [CodePointLengthLimit(api.InputLimits.reportReason)],
          onChanged: onChanged,
        ),
        if (note case final note?) ...[
          const SizedBox(height: AppSpacing.s4),
          Text(
            note,
            style: AppText.caption.copyWith(color: tokens.textSecondary),
          ),
        ],
      ],
    );
  }
}

class _ConfirmSheet extends StatelessWidget {
  const _ConfirmSheet({
    required this.title,
    required this.message,
    required this.confirm,
    required this.cancel,
    required this.confirmVariant,
    this.otherLabel,
    this.cancelIsDefault = false,
    this.field,
  });

  /// What can be filled in before answering, above the buttons.
  final Widget? field;

  final String title;
  final String message;

  /// Null once there is nothing left to say yes to.
  final _Choice? confirm;
  final _Choice cancel;
  final AppButtonVariant confirmVariant;
  final String? otherLabel;

  /// The way out takes the filled button and the focus, and the choice steps back.
  final bool cancelIsDefault;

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
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: Text(
              title,
              style: AppText.body.copyWith(
                color: tokens.textPrimary,
                fontWeight: AppWeights.semi,
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.s8),
          Text(
            message,
            style: AppText.body.copyWith(color: tokens.textSecondary),
          ),
          const SizedBox(height: AppSpacing.s16),
          if (field case final input?) ...[
            input,
            const SizedBox(height: AppSpacing.s16),
          ],
          if (otherLabel case final other?) ...[
            AppButton(
              label: other,
              variant: AppButtonVariant.primary,
              full: true,
              onPressed: () => Navigator.of(context).pop(ConfirmAnswer.other),
            ),
            const SizedBox(height: AppSpacing.s8),
          ],
          Row(
            children: [
              Expanded(
                child: _Focused(
                  take: cancelIsDefault,
                  builder: (node) => AppButton(
                    key: cancel.key,
                    focusNode: node,
                    label: cancel.label,
                    variant: cancelIsDefault
                        ? AppButtonVariant.primary
                        : AppButtonVariant.ghost,
                    onPressed: () =>
                        Navigator.of(context).pop(ConfirmAnswer.cancel),
                  ),
                ),
              ),
              if (confirm case final yes?) ...[
                const SizedBox(width: AppSpacing.s8),
                Expanded(
                  child: AppButton(
                    key: yes.key,
                    label: yes.label,
                    variant: cancelIsDefault
                        ? AppButtonVariant.secondary
                        : confirmVariant,
                    onPressed: () =>
                        Navigator.of(context).pop(ConfirmAnswer.confirm),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

/// Gives its button the keyboard when [take] is set, once the sheet's own scope has it.
class _Focused extends StatefulWidget {
  const _Focused({required this.take, required this.builder});

  final bool take;
  final Widget Function(FocusNode? node) builder;

  @override
  State<_Focused> createState() => _FocusedState();
}

class _FocusedState extends State<_Focused> {
  final _node = FocusNode();

  @override
  void initState() {
    super.initState();
    if (!widget.take) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _node.requestFocus();
    });
  }

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(widget.take ? _node : null);
}
