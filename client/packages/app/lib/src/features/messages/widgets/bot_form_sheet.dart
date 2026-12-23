// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The small form a bot opens for a press: a few fields and a submit, `showAppSheet` (docs/design/desktop-vs-mobile.md rule 4).
/// See docs/decisions/0083-bot-token-reissue-select-menus-and-forms.md.
library;

import 'dart:async';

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
import '../../emoji/providers/emoji_catalog_provider.dart';
import '../../members/providers/known_mention_names.dart';
import '../../members/providers/member_presence.dart';
import '../../members/providers/user_profiles.dart';
import '../providers/bot_forms.dart';
import '../providers/message_api_actions.dart';
import '../../composer/providers/composer_attachment_drop.dart';
import '../../composer/widgets/composer_attachments.dart';
import 'bot_form_answers.dart';
import 'bot_form_choice_field.dart';
import 'bot_form_files_field.dart';
import 'bot_form_labels.dart';
import 'bot_form_paste.dart';
import 'message_text.dart';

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
  late final _answers = BotFormAnswers(
    widget.request.form,
    staging: (field) => ref.read(attachmentStagingFactoryProvider)(
      widget.request.channelId,
      limit: field.maxValues,
      holder: 'this field takes',
    ),
  )..addListener(_onAnswered);

  // One key per sheet, so a retry after a slow bot is the same submission.
  final String _submissionId = newMessageId();
  StreamSubscription<api.ServerEvent>? _events;
  Timer? _timer;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _events = ref.read(liveEventsProvider).listen((event) {
      if (event case api.InteractionAnswered(
        :final interactionId,
      ) when interactionId == _submissionId) {
        _timer?.cancel();
        if (mounted) _close();
      }
    });
  }

  void _onAnswered() => setState(() {});

  void _close() {
    final sheet = ModalRoute.of(context);
    // The question below may be open over the form.
    Navigator.of(context)
      ..popUntil((route) => route == sheet)
      ..pop();
  }

  /// Whether closing now would lose something. What was sent is with the bot.
  bool get _unsent => !_busy && _answers.isChanged;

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
    unawaited(_events?.cancel());
    _timer?.cancel();
    _answers.dispose();
    super.dispose();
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
            fields: _answers.fields,
            choices: _answers.choices,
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
      _fail(switch (e) {
        api.NotFoundException() =>
          'That form is no longer available. Press the button again.',
        api.ForbiddenException(code: null) when _answers.givesFiles =>
          'Could not send the form: you may not attach files in this channel.',
        _ => describeApiFailure('send the form', e),
      });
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
      child: _answers.hasFiles
          ? BotFormPaste(target: _pasteTarget, child: _body(tokens, form))
          : _body(tokens, form),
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
              'This form was opened by ${_bot() ?? 'a bot'}${_where()}. What you enter '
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
                  ..._between(0),
                  for (final (at, field) in form.fields.indexed) ...[
                    _field(field),
                    ..._between(at + 1),
                  ],
                ],
              ),
            ),
          ),
          if (_error case final error?) ...[
            const SizedBox(height: AppSpacing.s8),
            AppErrorState(
              message: error,
              onRetry: _answers.isComplete ? _submit : null,
              onDismiss: () => setState(() => _error = null),
            ),
          ],
          const SizedBox(height: AppSpacing.s12),
          AppButton(
            label: form.submitLabel ?? 'Submit',
            variant: AppButtonVariant.primary,
            full: true,
            busy: _busy,
            disabled: _busy || !_answers.isComplete,
            onPressed: _submit,
          ),
        ],
      ),
    );
  }

  String? _bot() {
    final botId = widget.request.botId;
    final name = botId == null
        ? null
        : ref.watch(userProfileProvider(botId)).valueOrNull?.displayName;
    return name == null || name.isEmpty ? null : name;
  }

  String _where() {
    final channel = ref
        .watch(channelByIdProvider(widget.request.channelId))
        .valueOrNull;
    return channel == null ? '' : ' in #${channel.name}';
  }

  /// The first field that asks for files and has room for one more.
  ComposerAttachmentDropTarget? _pasteTarget() {
    if (_busy) return null;
    final fields = widget.request.form.fields.where(
      (field) => field.kind == api.BotFieldKind.files,
    );
    final open = fields.where((field) => !_answers.files(field).isFull);
    final field = open.firstOrNull ?? fields.first;
    return botFormFileTarget(field, _answers.files(field));
  }

  List<Widget> _between(int at) => [
    for (final one in widget.request.form.texts)
      if (one.at == at) _FormText(one.text),
  ];

  Widget _field(api.BotFormField field) => switch (field.kind) {
    api.BotFieldKind.text => _textField(field),
    api.BotFieldKind.files => BotFormFilesField(
      field: field,
      files: _answers.files(field),
      botName: _bot() ?? 'this bot',
      enabled: !_busy,
    ),
    _ => BotFormChoiceField(
      field: field,
      chosen: _answers.chosen(field),
      enabled: !_busy,
      onChosen: (chosen) => _answers.choose(field, chosen),
    ),
  };

  Widget _textField(api.BotFormField field) => LabeledField(
    label: botFieldLabel(field),
    description: botFieldHelper(field),
    child: AppInput(
      controller: _answers.typed(field),
      // An older app shows the description there, so the bot's server sends it twice.
      placeholder: field.placeholder == field.description
          ? null
          : field.placeholder,
      maxLength: field.maxLength,
      semanticLabel: field.label,
      minLines: field.multiline ? 3 : null,
      maxLines: field.multiline ? 6 : null,
      enabled: !_busy,
      onSubmitted: field.multiline
          ? null
          : (_) => _answers.isComplete ? _submit() : null,
    ),
  );
}

/// The bot's own words between two fields, drawn like a message.
class _FormText extends ConsumerWidget {
  const _FormText(this.text);

  final String text;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final members = ref.watch(membersProvider);
    return MessageBody(
      content: text,
      maskedLinks: true,
      knownUsernames: knownUsernamesFrom(members),
      knownRoleNames: knownRoleNamesFrom(members),
      customEmoji: ref.watch(customEmojiIndexProvider),
      runnable: false,
    );
  }
}
