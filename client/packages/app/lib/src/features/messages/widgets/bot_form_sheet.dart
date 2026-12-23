// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The small form a bot opens for a press: a few fields and a submit, `showAppSheet` (docs/design/desktop-vs-mobile.md rule 4).
/// See docs/decisions/0083-bot-token-reissue-select-menus-and-forms.md.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../api_failure.dart';
import '../../../ids.dart';
import '../../../providers/live_events.dart';
import '../../../widgets/confirm_dialog.dart';
import '../../../widgets/labeled_field.dart';
import '../../channels/providers/channel_by_id_provider.dart';
import '../../members/providers/user_profiles.dart';
import '../providers/bot_forms.dart';
import '../providers/message_api_actions.dart';
import 'bot_form_choice_field.dart';

/// How long a submission waits for the bot before it says so.
const Duration botFormTimeout = Duration(seconds: 5);

Future<void> showBotFormSheet(BuildContext context, BotFormRequest request) =>
    showAppSheet<void>(
      context,
      scrolls: true,
      // A drag would close it without the question about what was entered.
      enableDrag: false,
      builder: (context) => _BotFormSheet(request: request),
    );

class _BotFormSheet extends ConsumerStatefulWidget {
  const _BotFormSheet({required this.request});

  final BotFormRequest request;

  @override
  ConsumerState<_BotFormSheet> createState() => _BotFormSheetState();
}

class _BotFormSheetState extends ConsumerState<_BotFormSheet> {
  late final Map<String, TextEditingController> _controllers = {
    for (final field in widget.request.form.fields)
      if (field.kind == api.BotFieldKind.text)
        field.customId: TextEditingController(text: field.value),
  };

  /// What is picked in every field that is not typed in.
  late final Map<String, List<String>> _chosen = {
    for (final field in widget.request.form.fields)
      if (field.kind.hasOptions || field.kind.isPicked)
        field.customId: field.chosen,
  };
  late final Map<String, bool> _ticked = {
    for (final field in widget.request.form.fields)
      if (field.kind == api.BotFieldKind.checkbox)
        field.customId: field.value == 'true',
  };
  // One key per sheet, so a retry after a slow bot is the same submission.
  final String _submissionId = newMessageId();
  StreamSubscription<api.ServerEvent>? _answers;
  Timer? _timer;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _answers = ref.read(liveEventsProvider).listen((event) {
      if (event case api.InteractionAnswered(
        :final interactionId,
      ) when interactionId == _submissionId) {
        _timer?.cancel();
        if (mounted) _close();
      }
    });
  }

  void _close() {
    final sheet = ModalRoute.of(context);
    // The question below may be open over the form.
    Navigator.of(context)
      ..popUntil((route) => route == sheet)
      ..pop();
  }

  /// Whether closing now would lose something. What was sent is with the bot.
  bool get _unsent =>
      !_busy &&
      widget.request.form.fields.any((field) {
        final id = field.customId;
        if (_controllers[id] case final typed?) {
          return typed.text != (field.value ?? '');
        }
        if (_ticked[id] case final ticked?) {
          return ticked != (field.value == 'true');
        }
        return !listEquals(_chosen[id] ?? field.chosen, field.chosen);
      });

  Future<void> _askThenClose(bool closed) async {
    if (closed) return;
    final leave = await confirmChoice(
      context,
      title: 'Close this form?',
      message: 'What you entered was not sent and is lost.',
      confirmLabel: 'Close form',
      cancelLabel: 'Keep editing',
      confirmVariant: AppButtonVariant.danger,
    );
    if (leave && mounted) _close();
  }

  @override
  void dispose() {
    unawaited(_answers?.cancel());
    _timer?.cancel();
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  bool get _complete => widget.request.form.fields.every(_isAnswered);

  bool _isAnswered(api.BotFormField field) {
    if (_controllers[field.customId] case final typed?) {
      return !field.required || typed.text.trim().isNotEmpty;
    }
    if (_ticked[field.customId] case final ticked?) {
      return !field.required || ticked;
    }
    final chosen = _chosen[field.customId];
    if (chosen == null || (chosen.isEmpty && !field.required)) return true;
    return chosen.length >= field.minValues &&
        chosen.length <= field.maxValues &&
        (chosen.isNotEmpty || !field.required);
  }

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    _timer?.cancel();
    try {
      await ref
          .read(messageApiActionsProvider)
          .submitInteractionForm(
            channelId: widget.request.channelId,
            interactionId: widget.request.interactionId,
            id: _submissionId,
            fields: {
              for (final entry in _controllers.entries)
                entry.key: entry.value.text,
              for (final entry in _ticked.entries) entry.key: '${entry.value}',
            },
            choices: _chosen,
          );
      if (!mounted) return;
      _timer = Timer(
        botFormTimeout,
        () => _fail(
          'The bot did not answer. It may be offline, so try again in a moment.',
        ),
      );
    } on api.ApiException catch (e, stack) {
      api.reportFailure(api.LogTag.ui, 'submit the form', e, stack);
      _fail(
        e is api.NotFoundException
            ? 'That form is no longer available. Press the button again.'
            : describeApiFailure('send the form', e),
      );
    }
  }

  void _fail(String message) {
    _timer?.cancel();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = message;
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final form = widget.request.form;
    return PopScope(
      canPop: !_unsent,
      onPopInvokedWithResult: (closed, _) => unawaited(_askThenClose(closed)),
      child: _body(tokens, form),
    );
  }

  Widget _body(AppTokens tokens, api.BotForm form) {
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
          AppSheetHeader(
            form.title,
            padding: EdgeInsets.zero,
            trailing: AppIconButton(
              icon: AppIcons.dismiss,
              semanticLabel: 'Close',
              tooltip: 'Close',
              onPressed: () => Navigator.of(context).maybePop(),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.s4),
            child: Text(
              'This form was opened by ${_who()}${_where()}. What you enter '
              'goes to that bot, not to slim-m.',
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: AppSpacing.s12,
                children: [
                  const SizedBox(height: AppSpacing.s4),
                  for (final field in form.fields) _field(field),
                ],
              ),
            ),
          ),
          if (_error case final error?) ...[
            const SizedBox(height: AppSpacing.s8),
            AppErrorState(
              message: error,
              onRetry: _complete ? _submit : null,
              onDismiss: () => setState(() => _error = null),
            ),
          ],
          const SizedBox(height: AppSpacing.s12),
          AppButton(
            label: form.submitLabel ?? 'Submit',
            variant: AppButtonVariant.primary,
            full: true,
            busy: _busy,
            disabled: _busy || !_complete,
            onPressed: _submit,
          ),
        ],
      ),
    );
  }

  String _who() {
    final botId = widget.request.botId;
    final name = botId == null
        ? null
        : ref.watch(userProfileProvider(botId)).valueOrNull?.displayName;
    return name == null || name.isEmpty ? 'a bot' : name;
  }

  String _where() {
    final channel = ref
        .watch(channelByIdProvider(widget.request.channelId))
        .valueOrNull;
    return channel == null ? '' : ' in #${channel.name}';
  }

  Widget _field(api.BotFormField field) {
    final id = field.customId;
    if (_controllers[id] case final controller?) {
      return _textField(field, controller);
    }
    return BotFormChoiceField(
      field: field,
      chosen: _chosen[id] ?? const [],
      ticked: _ticked[id] ?? false,
      enabled: !_busy,
      onChosen: (chosen) => setState(() => _chosen[id] = chosen),
      onTicked: (ticked) => setState(() => _ticked[id] = ticked),
    );
  }

  Widget _textField(api.BotFormField field, TextEditingController controller) =>
      LabeledField(
        label: botFieldLabel(field),
        helper: field.description,
        child: AppInput(
          controller: controller,
          placeholder: field.placeholder,
          maxLength: field.maxLength,
          semanticLabel: field.label,
          minLines: field.multiline ? 3 : null,
          maxLines: field.multiline ? 6 : null,
          enabled: !_busy,
          onChanged: (_) => setState(() {}),
          onSubmitted: field.multiline
              ? null
              : (_) => _complete ? _submit() : null,
        ),
      );
}
