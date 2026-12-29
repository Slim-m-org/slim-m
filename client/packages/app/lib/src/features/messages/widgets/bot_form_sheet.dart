// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The small form a bot opens for a press: a few fields and a submit, `showAppSheet` (docs/design/desktop-vs-mobile.md rule 4).
/// See docs/decisions/0083-bot-token-reissue-select-menus-and-forms.md.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart' show Channel;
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
import 'bot_form_places.dart';
import 'message_text.dart';

/// How long a submission waits for the bot before it says so.
const Duration botFormTimeout = Duration(seconds: 5);

/// With less room than this at normal text size the title scrolls with the fields.
const double _roomForHeader = 420;

Future<void> showBotFormSheet(BuildContext context, BotFormRequest request) =>
    showAppSheet<void>(
      context,
      scrolls: true,
      // A drag would close it without the question about what was entered.
      enableDrag: false,
      builder: (context) => _BotFormSheet(request: request),
    );

enum _Phase {
  editing,

  /// On its way to the server.
  sending,

  /// The server has it, and the bot has time to answer.
  waiting,

  /// The bot let that time pass. An answer still closes the form.
  silent,
}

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
      swapsFor: field.maxValues == 1
          ? (file) => field.takesFile(file.filename, file.contentType)
          : null,
    ),
  )..addListener(_onAnswered);

  // One key per sheet, so a retry after a slow bot is the same submission.
  final String _submissionId = newMessageId();
  StreamSubscription<api.ServerEvent>? _events;
  Timer? _timer;
  _Phase _phase = _Phase.editing;
  String? _error;

  /// Closing was asked for while the answers were on their way.
  bool _closing = false;

  /// Submit was pressed too early, so each field says what it lacks.
  bool _pointing = false;

  final _notice = GlobalKey();
  late final _places = {
    for (final field in widget.request.form.fields) field.customId: GlobalKey(),
  };

  /// The channel was there while the form was open.
  bool _hadChannel = false;

  bool get _editable => _phase == _Phase.editing;
  bool get _busy => _phase == _Phase.sending || _phase == _Phase.waiting;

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
    if (sheet == null || !sheet.isActive) return;
    // The question below may be open over the form.
    Navigator.of(context)
      ..popUntil((route) => route == sheet)
      ..pop();
  }

  /// Whether closing now would lose something. What was sent is with the bot.
  bool get _mayClose => switch (_phase) {
    _Phase.editing => !_answers.isChanged,
    _Phase.sending => false,
    _Phase.waiting || _Phase.silent => true,
  };

  Future<void> _askThenClose(bool closed) async {
    if (closed) return;
    final sending = _phase == _Phase.sending;
    if (sending && !_closing) {
      setState(() => _closing = true);
      return showFormPlace(_notice);
    }
    final leave = await confirmChoice(
      context,
      title: 'Close this form?',
      message: sending
          ? 'It is still being sent. If that fails, what you entered is lost.'
          : 'What you entered was not sent and is lost.',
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

  /// The first field that holds the form back.
  api.BotFormField? get _lacking => widget.request.form.fields
      .where((field) => _answers.problem(field) != null)
      .firstOrNull;

  Future<void> _submit() async {
    if (!_editable) return;
    // Leaving a field may still pick what was typed in it.
    final focus = FocusManager.instance;
    final at = focus.primaryFocus;
    if (at?.context?.findAncestorWidgetOfExactType<EditableText>() != null) {
      at?.unfocus();
      focus.applyFocusChangesIfNeeded();
    }
    if (_lacking case final field?) {
      setState(() => _pointing = true);
      final place = _places[field.customId]!;
      showFormPlace(place);
      return focusFormPlace(place);
    }
    setState(() {
      _phase = _Phase.sending;
      _pointing = false;
      _error = null;
    });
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
      if (_closing) return _close();
      setState(() => _phase = _Phase.waiting);
      _timer = Timer(
        botFormTimeout,
        () => _stop(
          _Phase.silent,
          'Your answers were sent, but the bot did not answer. It may have '
          'them. Sending them again does not reach it, so open the form again '
          'to start over.',
        ),
      );
    } on api.ConflictException catch (e, stack) {
      api.reportFailure(api.LogTag.ui, 'submit the form', e, stack);
      // Refused before it was taken, so the same answers can still be sent.
      if (e.code == api.ConflictException.botAwayCode) {
        return _stop(
          _Phase.editing,
          'That bot is offline right now, so the form was not sent. '
          'What you entered is kept.',
        );
      }
      _stop(
        _Phase.silent,
        'This form was sent before, with what you had entered then. Open it '
        'again to start over.',
      );
    } on api.ApiException catch (e, stack) {
      api.reportFailure(api.LogTag.ui, 'submit the form', e, stack);
      final channel = ref.read(channelByIdProvider(widget.request.channelId));
      if (e is api.ForbiddenException &&
          _hadChannel &&
          channel is AsyncData<Channel?> &&
          channel.value == null) {
        return _stop(_Phase.silent, 'That channel is gone, and the form too.');
      }
      _stop(_Phase.editing, switch (e) {
        api.NotFoundException() =>
          'That form is no longer available. Press the button again.',
        api.ForbiddenException(code: null, reason: null)
            when _answers.givesFiles =>
          'Could not send the form: you may not attach files in this channel.',
        _ => describeApiFailure('send the form', e),
      });
    }
  }

  void _stop(_Phase phase, String message) {
    if (!mounted) return;
    setState(() {
      _phase = phase;
      _closing = false;
      _error = message;
    });
    showFormPlace(_notice);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final form = widget.request.form;
    return PopScope(
      canPop: _mayClose,
      onPopInvokedWithResult: (closed, _) => unawaited(_askThenClose(closed)),
      child: _answers.hasFiles
          ? BotFormPaste(target: _pasteTarget, child: _body(tokens, form))
          : _body(tokens, form),
    );
  }

  Widget _body(AppTokens tokens, api.BotForm form) => Padding(
    padding: const EdgeInsets.fromLTRB(
      AppSpacing.s16,
      0,
      AppSpacing.s16,
      AppSpacing.s16,
    ),
    child: LayoutBuilder(
      builder: (context, room) {
        final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
        final isLow = room.maxHeight < _roomForHeader * scale;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!isLow) ..._header(tokens, form, close: _closeButton()),
            // The keys keep the field that has the caret when a keyboard opens.
            Flexible(
              key: const ValueKey('scrolls'),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (isLow) ..._header(tokens, form),
                    KeyedSubtree(
                      key: const ValueKey('fields'),
                      child: _fields(form),
                    ),
                    if (_noticeOf(tokens) case final notice?)
                      Padding(
                        key: _notice,
                        padding: const EdgeInsets.only(top: AppSpacing.s12),
                        child: notice,
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.s12),
            Row(
              spacing: AppSpacing.s8,
              children: [
                Expanded(
                  child: AppButton(
                    label: form.submitLabel ?? 'Submit',
                    variant: AppButtonVariant.primary,
                    full: true,
                    busy: _busy,
                    disabled: !_editable,
                    onPressed: _submit,
                  ),
                ),
                // The title may be scrolled away.
                if (isLow) _closeButton(),
              ],
            ),
          ],
        );
      },
    ),
  );

  Widget _closeButton() => AppIconButton(
    icon: AppIcons.dismiss,
    semanticLabel: 'Close',
    tooltip: 'Close',
    onPressed: () => Navigator.of(context).maybePop(),
  );

  List<Widget> _header(AppTokens tokens, api.BotForm form, {Widget? close}) => [
    AppSheetHeader(form.title, padding: EdgeInsets.zero, trailing: close),
    Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s4),
      child: Text(
        'This form was opened by ${_bot() ?? 'a bot'}${_where()}. What you enter '
        'goes to that bot, not to slim-m.',
        style: AppText.caption.copyWith(color: tokens.textSecondary),
      ),
    ),
  ];

  Widget _fields(api.BotForm form) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: AppSpacing.s12,
    children: [
      const SizedBox(height: AppSpacing.s4),
      ..._between(0),
      for (final (at, field) in form.fields.indexed) ...[
        _place(field),
        ..._between(at + 1),
      ],
    ],
  );

  /// [field], and under it what it lacks once Submit was pressed.
  Widget _place(api.BotFormField field) {
    final problem = _pointing ? _answers.problem(field) : null;
    return Column(
      key: _places[field.customId],
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: AppSpacing.s4,
      children: [
        _field(field),
        if (problem != null)
          Semantics(
            container: true,
            liveRegion: field == _lacking,
            label: '${field.label}: $problem',
            excludeSemantics: true,
            child: Text(
              problem,
              style: AppText.caption.copyWith(
                color: Theme.of(context).extension<AppTokens>()!.dangerText,
              ),
            ),
          ),
      ],
    );
  }

  /// What the last send came to, or what closing waits for.
  Widget? _noticeOf(AppTokens tokens) {
    if (_error case final error?) {
      return AppErrorState(
        message: error,
        onRetry: _editable ? _submit : null,
        onDismiss: _editable
            ? () => setState(() => _error = null)
            : () => Navigator.of(context).maybePop(),
        dismissLabel: _editable ? 'Dismiss' : 'Close form',
      );
    }
    if (!_closing) return null;
    return Semantics(
      liveRegion: true,
      child: Text(
        'Closing once this is sent.',
        style: AppText.caption.copyWith(color: tokens.textSecondary),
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
    if (channel == null) return '';
    _hadChannel = true;
    return ' in #${channel.name}';
  }

  /// The first field that asks for files and has room for one more.
  ComposerAttachmentDropTarget? _pasteTarget() {
    if (!_editable) return null;
    final fields = widget.request.form.fields.where(
      (field) => field.kind == api.BotFieldKind.files,
    );
    final open = fields.where((field) => !_answers.files(field).isFull);
    final field = open.firstOrNull ?? fields.first;
    return botFormFileTarget(_answers.files(field));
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
      enabled: _editable,
    ),
    _ => BotFormChoiceField(
      field: field,
      chosen: _answers.chosen(field),
      enabled: _editable,
      onChosen: (chosen) => _answers.choose(field, chosen),
      onSearch: (text) => _answers.search(field, text),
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
      enabled: _editable || _phase == _Phase.silent,
      readOnly: !_editable,
      onSubmitted: field.multiline ? null : (_) => unawaited(_submit()),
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
