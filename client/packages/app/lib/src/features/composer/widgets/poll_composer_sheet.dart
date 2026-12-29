// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The sheet the composer's poll button opens: a question and its options,
/// sent through `POST /channels/{id}/messages/polls`
/// ([api.SlimmApiMessages.sendPollMessage]).
///
/// Options are a real add/remove list now, not four fixed fields with the
/// last two marked "(optional)": [_minOptions] mirrors the
/// server's own `store::polls::MIN_OPTIONS`, the most is what it says it takes, and a row past
/// the minimum carries its own remove button. A live, inert preview of
/// [PollView] renders below the fields as they are typed, so what "Send
/// poll" produces is not a guess.
library;

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../api_failure.dart';
import '../../../ids.dart';
import '../../messages/providers/message_extras.dart';
import '../../messages/providers/send_answer.dart';
import '../../../providers/providers.dart';
import '../../../providers/server_info.dart';
import '../../emoji/widgets/emoji_field_picker.dart';
import 'poll_view.dart';
import '../../settings/widgets/settings_select_row.dart';
import '../../settings/widgets/settings_toggle_row.dart';
import '../../../widgets/text_insert.dart';
import '../providers/composer_actions.dart';

/// Mirrors `store::polls::MIN_OPTIONS`: below this a poll is not a choice.
const _minOptions = 2;

/// What a server without [api.Version.pollMaxOptions] takes; one that has it
/// also takes several votes for each person.
const _maxOptionsBefore = 4;

/// Mirrors `store::polls::MAX_QUESTION_CHARS`.
const _maxQuestionChars = api.InputLimits.pollQuestion;

/// Mirrors `store::polls::MAX_OPTION_CHARS`.
const _maxOptionChars = api.InputLimits.pollOption;

Future<void> showPollComposerSheet(BuildContext context, String channelId) {
  return showAppSheet<void>(
    context,
    semanticLabel: 'New poll',
    // Bounded, so the fields scroll under a Send button that never leaves the bottom edge.
    scrolls: true,
    builder: (context) => _PollComposerSheet(channelId: channelId),
  );
}

class _PollComposerSheet extends ConsumerStatefulWidget {
  const _PollComposerSheet({required this.channelId});

  final String channelId;

  @override
  ConsumerState<_PollComposerSheet> createState() => _PollComposerSheetState();
}

class _PollComposerSheetState extends ConsumerState<_PollComposerSheet> {
  final _question = TextEditingController();
  final _options = List.generate(_minOptions, (_) => TextEditingController());
  final _optionFocus = List.generate(_minOptions, (_) => FocusNode());

  final _pollId = RetryId(newMessageId);
  bool _submitting = false;
  String? _error;
  _PollLength _length = _PollLength.never;
  _PollVotes _votes = _PollVotes.one;

  int? get _pollMaxOptions =>
      ref.read(serverInfoProvider).valueOrNull?.pollMaxOptions;

  int get _maxOptions => _pollMaxOptions ?? _maxOptionsBefore;

  @override
  void dispose() {
    _question.dispose();
    for (final controller in _options) {
      controller.dispose();
    }
    for (final node in _optionFocus) {
      node.dispose();
    }
    super.dispose();
  }

  List<String> get _filledOptions =>
      _options.map((c) => c.text.trim()).where((t) => t.isNotEmpty).toList();

  bool get _canSubmit =>
      !_submitting &&
      _question.text.trim().isNotEmpty &&
      _filledOptions.length >= _minOptions;

  /// Names what is missing rather than sitting disabled with no reason -
  /// the same "say why" treatment the design language asks of any control
  /// that cannot currently be used.
  String get _buttonLabel {
    if (_submitting) return 'Sending...';
    if (_question.text.trim().isEmpty) return 'Add a question';
    if (_filledOptions.length < _minOptions) return 'Add at least 2 options';
    return 'Send poll';
  }

  /// [field] with its emoji button, which opens the picker under it.
  Widget _withEmoji(
    TextEditingController controller,
    String field,
    Widget Function(Widget button) build,
  ) => EmojiFieldPicker(
    semanticLabel: 'Insert emoji in $field',
    onSelect: (emoji) {
      insertAtSelection(controller, emoji);
      setState(() {});
    },
    builder: (context, button) => build(button),
  );

  /// One way of voting at a time, so turning one on turns the other off.
  void _setVotes(_PollVotes votes, bool isOn) =>
      setState(() => _votes = isOn ? votes : _PollVotes.one);

  void _addOption() {
    if (_options.length >= _maxOptions) return;
    final node = FocusNode();
    setState(() {
      _options.add(TextEditingController());
      _optionFocus.add(node);
    });
    // The row only exists after this frame builds.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) node.requestFocus();
    });
  }

  void _removeOption(int index) {
    if (_options.length <= _minOptions) return;
    final node = _optionFocus.removeAt(index);
    setState(() => _options.removeAt(index).dispose());
    WidgetsBinding.instance.addPostFrameCallback((_) => node.dispose());
  }

  Future<void> _submit() async {
    setState(() {
      _submitting = true;
      _error = null;
    });
    final question = _question.text.trim();
    final options = _filledOptions;
    final container = ProviderScope.containerOf(context, listen: false);
    try {
      final sent = await container
          .read(composerActionsProvider)
          .sendPollMessage(
            channelId: widget.channelId,
            id: _pollId.forRequest((
              question: question,
              options: options.join('\u0000'),
              length: _length,
              votes: _votes,
            )),
            poll: api.NewPoll(
              question: question,
              options: options,
              closeAt: _length.closeAt(clock.now()),
              ranked: _votes == _PollVotes.ranked,
              multiple: _votes == _PollVotes.several,
            ),
          );
      final store = await container.read(storeProvider.future);
      await applySendAnswer(
        sent,
        store: store,
        extras: container.read(messageExtrasProvider.notifier),
      );
      if (mounted) dismissAppSheet<void>(context);
    } on api.ApiException catch (e, stack) {
      api.reportFailure(api.LogTag.ui, 'create the poll', e, stack);
      if (mounted) {
        setState(() => _error = describeApiFailure('send the poll', e));
      }
    } finally {
      // Any escape, not just ApiException, must not wedge "Sending..." on.
      if (mounted) setState(() => _submitting = false);
    }
  }

  /// The same [PollView] the transcript renders, fed placeholder text for
  /// whatever has not been typed yet, so a still-empty field shows its own
  /// row rather than nothing - the composer's option count is exactly the
  /// preview's option count.
  api.Poll get _previewPoll => api.Poll(
    question: _question.text.trim().isEmpty
        ? 'Your question'
        : _question.text.trim(),
    options: [
      for (var i = 0; i < _options.length; i++)
        api.PollOption(
          position: i,
          label: _options[i].text.trim().isEmpty
              ? 'Option ${i + 1}'
              : _options[i].text.trim(),
          votes: 0,
        ),
    ],
    totalVotes: 0,
    votedOption: null,
    closeAt: _length.closeAt(clock.now()),
    closed: false,
    ranked: _votes == _PollVotes.ranked,
    multiple: _votes == _PollVotes.several,
  );

  @override
  Widget build(BuildContext context) {
    ref.watch(serverInfoProvider);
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
          Text(
            'New poll',
            style: AppText.body.copyWith(
              color: tokens.textPrimary,
              fontWeight: AppWeights.semi,
            ),
          ),
          const SizedBox(height: AppSpacing.s4),
          Text(
            '$_minOptions to $_maxOptions options. Votes are anonymous.',
            style: AppText.caption.copyWith(color: tokens.textSecondary),
          ),
          const SizedBox(height: AppSpacing.s12),
          Flexible(child: SingleChildScrollView(child: _fields(context))),
          const SizedBox(height: AppSpacing.s12),
          if (_error != null) ...[
            AppErrorState(message: _error!),
            const SizedBox(height: AppSpacing.s8),
          ],
          AppButton(
            label: _buttonLabel,
            variant: AppButtonVariant.primary,
            full: true,
            disabled: !_canSubmit,
            onPressed: _submit,
          ),
        ],
      ),
    );
  }

  /// The question, the options, the settings and the preview: everything that scrolls above Send.
  Widget _fields(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final canAddOption = _options.length < _maxOptions;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _withEmoji(
          _question,
          'the question',
          (button) => AppInput(
            controller: _question,
            placeholder: 'Ask a question',
            autofocus: true,
            maxLength: _maxQuestionChars,
            trailing: button,
            onChanged: (_) => setState(() {}),
            semanticLabel: 'Poll question',
          ),
        ),
        const SizedBox(height: AppSpacing.s8),
        AnimatedSize(
          duration: AppMotion.reducedSize(context, AppMotion.fast),
          alignment: Alignment.topCenter,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < _options.length; i++)
                Padding(
                  // Keyed so a row keeps its own focus node when an earlier one is removed.
                  key: ObjectKey(_optionFocus[i]),
                  padding: const EdgeInsets.only(bottom: AppSpacing.s8),
                  child: _withEmoji(
                    _options[i],
                    'option ${i + 1}',
                    (button) => Row(
                      children: [
                        Expanded(
                          child: AppInput(
                            controller: _options[i],
                            placeholder: 'Option ${i + 1}',
                            focusNode: _optionFocus[i],
                            maxLength: _maxOptionChars,
                            trailing: button,
                            onChanged: (_) => setState(() {}),
                            semanticLabel: 'Option ${i + 1}',
                          ),
                        ),
                        // Only for a row past the minimum: the first two options are required, so nothing removes them.
                        if (i >= _minOptions) ...[
                          const SizedBox(width: AppSpacing.s8),
                          AppIconButton(
                            icon: AppIcons.dismiss,
                            semanticLabel: 'Remove option ${i + 1}',
                            onPressed: () => _removeOption(i),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (canAddOption)
          AppButton(
            label: 'Add option',
            icon: AppIcons.add,
            variant: AppButtonVariant.ghost,
            full: true,
            onPressed: _addOption,
          )
        else
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.s8),
            child: Text(
              'Maximum of $_maxOptions options.',
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
          ),
        SettingsSelectRow<_PollLength>(
          label: 'Closes',
          value: _length,
          sheetTitle: 'Closes',
          choices: [
            for (final length in _PollLength.values)
              SettingsChoice(value: length, label: length.label),
          ],
          onChanged: (length) => setState(() => _length = length),
        ),
        SettingsToggleRow(
          label: 'Ranked choice',
          description:
              'Voters rank options, dropping the last until one has a majority.',
          value: _votes == _PollVotes.ranked,
          onChanged: (value) => _setVotes(_PollVotes.ranked, value),
          semanticLabel: 'Ranked choice',
        ),
        if (_pollMaxOptions != null)
          SettingsToggleRow(
            label: 'Several answers',
            description: 'Everybody can pick more than one option.',
            value: _votes == _PollVotes.several,
            onChanged: (value) => _setVotes(_PollVotes.several, value),
            semanticLabel: 'Several answers',
          ),
        const SizedBox(height: AppSpacing.s12),
        Text(
          'Preview',
          style: AppText.caption.copyWith(color: tokens.textSecondary),
        ),
        const SizedBox(height: AppSpacing.s4),
        // Inert: nothing here can be voted on, and a closed badge would not be true of a poll that does not exist yet.
        IgnorePointer(
          child: ExcludeFocus(
            child: Opacity(
              opacity: 0.7,
              child: ExcludeSemantics(
                child: PollView(
                  poll: _previewPoll,
                  onVote: (_) {},
                  onRank: (_) {},
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

enum _PollVotes { one, several, ranked }

/// How long a new poll stays open.
enum _PollLength {
  never('Never', null),
  hour('In 1 hour', Duration(hours: 1)),
  day('In 1 day', Duration(days: 1)),
  threeDays('In 3 days', Duration(days: 3)),
  week('In 1 week', Duration(days: 7));

  const _PollLength(this.label, this.duration);

  final String label;
  final Duration? duration;

  int? closeAt(DateTime now) => switch (duration) {
    final d? => now.add(d).millisecondsSinceEpoch,
    null => null,
  };
}
