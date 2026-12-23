// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The message composer: a bordered card, its affordances, and the hint row
/// beneath it.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
// Unaliased: `uploadAttachment` is an extension method, visible only where imported.
import 'package:slimm_api/api.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../members/providers/bot_commands.dart';
import '../providers/composer_attachment_drop.dart';
import '../providers/composer_panel.dart';
import '../../modules/providers/module_panels.dart';
import '../../modules/providers/app_launch.dart';
import '../providers/slash_command.dart';
import '../../channels/providers/slow_mode_controller.dart';
import '../../messages/providers/typing_controller.dart';
import '../providers/command_refused.dart';
import '../../messages/widgets/attachment_picker.dart';
import '../../../providers/server_info.dart';
import 'composer_action_bar.dart';
import 'composer_attachment_actions.dart';
import 'composer_attachment_tray.dart' show attachmentSendBlockReason;
import 'composer_attachments.dart';
import 'composer_autocomplete_controller.dart';
import 'composer_autocomplete_watch.dart';
import 'composer_autocomplete_strip.dart';
import 'composer_autocomplete_items.dart';
import 'composer_bot_mention_help.dart';
import 'composer_bot_mentions.dart';
import 'composer_clipboard_image.dart';
import 'composer_clipboard_paste.dart';
import 'composer_code_blocks.dart';
import '../../settings/providers/ui_sound_settings.dart'
    show messageSentSignalProvider;
import 'composer_send_focus.dart';
import 'composer_send_gate.dart';
import 'composer_drop_registration.dart';
import 'composer_extras.dart';
import 'composer_frame.dart';
import 'composer_edit_last.dart';
import 'composer_key_handler.dart';
import 'composer_focus_registration.dart';
import 'composer_mention_help_state.dart';
import 'composer_text_stats.dart';
import '../../emoji/widgets/emoji_picker.dart';
import 'composer_gif_command.dart';
import 'composer_command_run.dart';
import '../../../widgets/text_insert.dart';
import '../../messages/widgets/typing_indicator.dart';

class Composer extends ConsumerStatefulWidget {
  const Composer({
    super.key,
    required this.controller,
    required this.channelId,
    required this.channelName,
    required this.onSend,
    this.onQueueSend,
    required this.onTakeLine,
    this.replyToId,
    this.onCommandPosted,
    this.clipboardPasteStart = startClipboardImagePaste,
    this.clipboardPasteStop = stopClipboardImagePaste,
    this.clipboardFilePasteStart = startClipboardFilePaste,
  });

  final TextEditingController controller;
  final String channelId;
  final String channelName;

  /// Sends the composed text plus whatever attachments were staged before
  /// the send. Ids are already-uploaded attachment ids (see
  /// `SlimmApiAttachments.uploadAttachment`); staging happens here so the
  /// upload finishes before the send request ever goes out.
  /// The send button is disabled while anything staged has not resolved to
  /// an id yet, so this never receives fewer ids than what is visibly
  /// attached.
  final Future<void> Function(StagedSend attachments) onSend;

  /// Takes the composed text now and returns the send to run once the staged
  /// uploads finish, so Send pressed mid-upload still goes out on its own.
  final Future<void> Function(StagedSend) Function()? onQueueSend;

  /// Takes a spoken `/tts` line and the reply as a message to post once the server accepts it.
  final Future<void> Function(StagedSend) Function(String line) onTakeLine;

  /// The message a slash command's output replies to, and what runs once it posted.
  final String? replyToId;
  final VoidCallback? onCommandPosted;

  /// The Ctrl+V seam (see `composer_clipboard_image.dart`): real on web, a
  /// no-op everywhere else. Parameters rather than a direct call so a test
  /// can hand over a fake that fires synchronously, since nothing about a
  /// real browser paste event can be produced from a widget test.
  final void Function(PastedImageHandler onImage) clipboardPasteStart;

  /// Takes the same callback [clipboardPasteStart] was given, which is also
  /// the ownership token that stops this from tearing down a *different*
  /// caller's still-active registration - see the web implementation's own
  /// doc for the race this closes.
  final void Function(PastedImageHandler onImage) clipboardPasteStop;

  /// Also takes every pasted file, not just an image, on the web.
  final void Function(PastedImageHandler onImage, PastedFilesHandler onFiles)
  clipboardFilePasteStart;

  @override
  ConsumerState<Composer> createState() => _ComposerState();
}

class _ComposerState extends ConsumerState<Composer> {
  ComposerTextStats _stats = ComposerTextStats.of('');
  late AttachmentStagingController _attachments;

  /// Shown inline above the action bar: a picker that would not open, or a
  /// clipboard paste that failed. Both are "could not get you an
  /// attachment", the one band `ComposerBanners` reserves for it.
  String? _attachmentError;
  late final FocusNode _focus = FocusNode(onKeyEvent: _keys.handle);
  late final _keys = ComposerKeyHandler(
    text: widget.controller,
    autocomplete: _autocomplete,
    onPasteChord: () {
      // The staging the paste began in, not whichever one is docked when the clipboard has been read.
      final target = _attachments;
      unawaited(
        pasteClipboardImageFromKeystroke(
          target.stage,
          _setAttachmentError,
          textWins: true,
          stageFile: target.stageFile,
        ),
      );
    },
    onEditLast: () =>
        editLastOwnMessage(ref, widget.channelId, isMounted: () => mounted),
    onAccept: _accept,
  );
  late final _actions = ComposerAttachmentActions(
    ref: ref,
    context: () => context,
    focus: _focus,
    attachments: () => _attachments,
    setError: _setAttachmentError,
    isMounted: () => mounted,
  );
  final _pickerController = ComposerPickerController();
  late final _codePaste = ComposerCodePaste(widget.controller);

  /// `Version.gifSearchEnabled`, refreshed in [build]; see [_openActions].
  bool _gifSearchEnabled = false;

  /// Seconds left before slow mode allows another send, refreshed in
  /// [build] from [slowModeRemainingSecondsProvider]; see [ComposerSendGate.canSend].
  int _slowModeRemaining = 0;

  final _focusRegistration = ComposerFocusRegistration();

  /// Keyed by [Composer.channelId]; the channel drop zone reaches the staging through it.
  final _drop = ComposerDropRegistration();

  final _autocomplete = ComposerAutocompleteController();
  List<SlashCommand> _slashCommands = const [];
  List<App> _apps = const [];
  bool _hasPanels = false;
  List<ChannelBotCommand> _botCommands = const [];

  final _mentionHelp = ComposerMentionHelp();
  String? _commandError;
  final _commands = ComposerCommandRun();

  ComposerSendGate get _gate => ComposerSendGate(
    commandRunning: _commands.running,
    stats: _stats,
    attachments: _attachments,
    slowModeRemaining: _slowModeRemaining,
  );

  /// Takes the text and reply at Send, so the clip goes to the channel it was recorded in even after a switch.
  Future<void> Function(StagedSend)? _takeVoiceSend() {
    final canTake =
        widget.onQueueSend != null &&
        !_commands.running &&
        _stats.overBy == null &&
        _slowModeRemaining <= 0 &&
        !widget.controller.text.trimLeft().startsWith('/');
    return canTake ? widget.onQueueSend!() : null;
  }

  /// Without a taken send it goes out only from the channel it was recorded in; after a switch it waits there.
  void _sendVoice(
    AttachmentStagingController staging,
    Future<void> Function(StagedSend)? taken,
  ) {
    if (taken != null) {
      staging.queueSend(taken);
      if (mounted) {
        if (identical(staging, _attachments)) {
          ref.read(messageSentSignalProvider.notifier).state++;
        }
        setState(() {});
      }
    } else if (mounted && identical(staging, _attachments)) {
      unawaited(_send());
    }
  }

  @override
  void initState() {
    super.initState();
    _autocomplete.addListener(_handleAutocompleteChange);
    _attachments = ref.read(attachmentStagingProvider(widget.channelId))
      ..addListener(_handleAttachmentsChange);
    _stats = ComposerTextStats.of(widget.controller.text);
    widget.controller.addListener(_handleChange);
    _focus.addListener(_handleFocusChange);
    _focusRegistration.bind(ref, _focus, isMounted: () => mounted);
    _rebindDropTarget();
    _commands.watchFailures(ref, widget.channelId, _reportCommandError);
  }

  @override
  void didUpdateWidget(covariant Composer oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Each channel keeps its own staging; see attachmentStagingProvider.
    if (oldWidget.channelId != widget.channelId) {
      _attachments.removeListener(_handleAttachmentsChange);
      _attachments = ref.read(attachmentStagingProvider(widget.channelId))
        ..addListener(_handleAttachmentsChange);
      setState(() {
        _attachmentError = null;
        _commandError = null;
        _mentionHelp.clear();
      });
      _autocomplete.resetSelection();
      _rebindDropTarget();
      _commands.watchFailures(ref, widget.channelId, _reportCommandError);
    }
  }

  void _rebindDropTarget() => _drop.bind(
    ref: ref,
    channelId: widget.channelId,
    target: () {
      final staging = _attachments;
      return ComposerAttachmentDropTarget(
        stage: staging.stage,
        stageFile: staging.stageFile,
        setError: _setAttachmentError,
      );
    },
    isMounted: () => mounted,
  );

  @override
  void dispose() {
    _focusRegistration.release(_focus);
    _drop.release();
    _commands.dispose();
    widget.controller.removeListener(_handleChange);
    _focus.removeListener(_handleFocusChange);
    widget.clipboardPasteStop(_actions.handlePastedImage);
    _autocomplete.dispose();
    _focus.dispose();
    _pickerController.dispose();
    _codePaste.dispose();
    _attachments.removeListener(_handleAttachmentsChange);
    super.dispose();
  }

  /// Every staging change (a pick appearing, an upload settling, a retry or
  /// a removal) rebuilds through here rather than a `setState` at each call
  /// site, so a state the controller reaches on its own (an upload finally
  /// resolving) repaints exactly like one a tap caused directly.
  void _handleAttachmentsChange() {
    if (mounted) setState(() {});
  }

  void _handleAutocompleteChange() {
    if (mounted) setState(() {});
  }

  /// Ctrl+V only reaches an image while this field genuinely has focus: the
  /// seam behind [Composer.clipboardPasteStart] is a single global listener
  /// (see `composer_clipboard_image_web.dart`), so it has to be handed off
  /// on every focus change rather than left running for the widget's whole
  /// life.
  void _handleFocusChange() {
    if (_focus.hasFocus) {
      // Tapping the field is how a phone gets its keyboard back from a panel.
      handComposerPanelToKeyboard(ref, widget.channelId);
      widget.clipboardPasteStart(_actions.handlePastedImage);
      widget.clipboardFilePasteStart(
        _actions.handlePastedImage,
        _actions.handlePastedFiles,
      );
    } else {
      widget.clipboardPasteStop(_actions.handlePastedImage);
    }
  }

  void _handleChange() {
    final stats = ComposerTextStats.of(widget.controller.text);
    final TextSelection(:isCollapsed, :extentOffset) =
        widget.controller.selection;
    // A range is no caret: its far end may already sit outside the trigger.
    final caret = isCollapsed ? extentOffset : -1;
    final query = composerQueryAt(widget.controller.text, caret, _botCommands);
    final changed = stats.changedFrom(_stats) || query != _autocomplete.query;
    final newlyMentioned = _mentionHelp.unseen(
      mentionedBotUsernames(
        widget.controller.text,
        _botCommands.map((c) => c.botUsername),
      ),
    );
    if (!changed && newlyMentioned.isEmpty) return;
    _autocomplete.setQuery(query);
    setState(() {
      _stats = stats;
      if (newlyMentioned.isNotEmpty) _mentionHelp.show(newlyMentioned);
    });
  }

  void _accept(AutocompleteSuggestion suggestion) => _autocomplete.accept(
    suggestion,
    widget.controller,
    onGif: () => _openGifSearch(''),
    onInserted: _focus.requestFocus,
  );

  // Only a tap moves browser focus onto the row; a key accept keeps the live input.
  void _acceptTap(AutocompleteSuggestion suggestion) => _autocomplete.accept(
    suggestion,
    widget.controller,
    onGif: () => _openGifSearch(''),
    onInserted: () => reattachFieldAfterButtonSend(context, _focus),
  );

  /// Replaces the current selection (or inserts at the caret) and leaves the
  /// caret [caretOffset] characters after the start of what was inserted.
  void _insert(String text, {int? caretOffset}) =>
      insertAtSelection(widget.controller, text, caretOffset: caretOffset);

  void _insertCodeFence() =>
      unawaited(insertCodeFromPicker(context, widget.controller, _focus));

  /// Touch density only: the Space's own emoji; native ones come from the
  /// keyboard. Desktop width reaches `ComposerPickerButton`'s panel instead.
  void _pickEmoji() =>
      unawaited(showSpaceEmojiSheet(context, onSelect: _insertPickedEmoji));

  void _insertPickedEmoji(String emoji) {
    _focus.requestFocus();
    _insert(emoji);
  }

  /// Re-focuses first so a soft keyboard stays up across the send, matching
  /// what the field's own submit action does.
  void _sendFromButton() {
    reattachFieldAfterButtonSend(context, _focus);
    unawaited(_send());
  }

  /// Clearing it up front, before a pick or a drop, also clears the last refusal.
  void _setAttachmentError(String? message) {
    if (message == null) _attachments.dismissRefusal();
    if (mounted) setState(() => _attachmentError = message);
  }

  void _openActions() => _actions.openActions(
    channelId: widget.channelId,
    canLaunch: _apps.isNotEmpty || _hasPanels,
    onInsertCode: _insertCodeFence,
    onCommandError: _reportCommandError,
  );

  void _onTyping(String _) => ref
      .read(typingControllerProvider(widget.channelId).notifier)
      .notifyTyping();

  void _reportCommandError(String message) {
    if (mounted) setState(() => _commandError = message);
  }

  void _openGifSearch(String query) {
    if (MediaQuery.sizeOf(context).width < kCompactWidth) {
      openComposerPanel(
        ref,
        widget.channelId,
        ComposerPanelRequest(ComposerPanel.gif, gifQuery: query),
      );
    } else {
      _pickerController.openGif(query);
    }
  }

  /// The keyboard returns for the staged GIF, so the panel leaves as it fills the space.
  void _pickedGifFromPanel(Attachment gif) {
    handComposerPanelToKeyboard(ref, widget.channelId);
    unawaited(_actions.stageGif(gif));
  }

  bool get _queuesSend =>
      widget.onQueueSend != null &&
      _gate.canQueue &&
      !widget.controller.text.trimLeft().startsWith('/');

  Future<void> _send() async {
    if (_queuesSend) {
      _attachments.queueSend(widget.onQueueSend!());
      setState(() {});
      return;
    }
    if (!_gate.canSend) return;
    final staging = _attachments;
    final channelId = widget.channelId;
    final done = _commands.run(
      ref: ref,
      channelId: channelId,
      controller: widget.controller,
      apps: _apps,
      commands: _slashCommands,
      hasStagedFile: !_attachments.isEmpty,
      gifSearchEnabled: _gifSearchEnabled,
      isMounted: () => mounted && widget.channelId == channelId,
      takeLine: widget.onTakeLine,
      openGif: _openGifSearch,
      clearError: () => setState(() => _commandError = null),
      onPosted: () => widget.onCommandPosted?.call(),
      replyToId: widget.replyToId,
      fail: _reportCommandError,
    );
    setState(() {});
    final handled = await done;
    if (mounted) setState(() => _commandError = handled ? _commandError : null);
    if (handled) return;
    try {
      await staging.sendReady(_commands.takeLineSend() ?? widget.onSend);
    } on CommandRefused catch (refused) {
      return _reportCommandError(refused.reason);
    }
    if (mounted) {
      ref.read(messageSentSignalProvider.notifier).state++;
      setState(_mentionHelp.clear);
    }
  }

  void _dismissMentionHelp(String username) =>
      setState(() => _mentionHelp.dismiss(username));

  @override
  Widget build(BuildContext context) {
    final touch = AppTouchTargets.of(context);
    // In build because both sources are watched and can arrive late.
    _slashCommands = ref.watch(slashCommandProvider).valueOrNull ?? const [];
    _apps = ref.watch(appLaunchProvider).valueOrNull ?? const [];
    _hasPanels =
        ref.watch(modulePanelsProvider).valueOrNull?.isNotEmpty ?? false;
    _botCommands =
        ref.watch(channelBotCommandsProvider(widget.channelId)).valueOrNull ??
        const [];
    _autocomplete.setSuggestions(
      watchAutocompleteSuggestions(
        ref,
        query: _autocomplete.query,
        channelId: widget.channelId,
        slashCommands: _slashCommands,
        apps: _apps,
        botCommands: _botCommands,
        gifSearch: _gifSearchEnabled,
      ),
    );
    _gifSearchEnabled = ref.watch(
      serverInfoProvider.select(
        (info) => info.valueOrNull?.gifSearchEnabled ?? false,
      ),
    );
    _slowModeRemaining = ref.watch(
      slowModeRemainingSecondsProvider(widget.channelId),
    );

    return ComposerFrame(
      channelId: widget.channelId,
      fields: _fields(touch),
      charCount: _stats.charCount,
      stageFile: _actions.stageFile,
      onBrowse: () =>
          unawaited(_actions.pickAttachment(AttachmentSource.mediaLibrary)),
      showGifTab: _gifSearchEnabled,
      onSelectEmoji: _insert,
      onPickedGif: _pickedGifFromPanel,
    );
  }

  /// Everything above the footer: mention help, banners, autocomplete and the action bar.
  Widget _fields(bool touch) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ComposerBotMentionHelpList(
        visibleUsernames: _mentionHelp.visible,
        allBotCommands: _botCommands,
        onDismiss: _dismissMentionHelp,
      ),
      ComposerBanners(
        attachmentError: _attachmentError,
        onDismissAttachmentError: () => setState(() => _attachmentError = null),
        commandError: _commandError,
        onDismissCommandError: () => setState(() => _commandError = null),
        overLimitBy: _stats.overBy,
        slowModeRemainingSeconds: _slowModeRemaining,
        attachments: _attachments,
      ),
      ComposerCodePasteOffer(paste: _codePaste),
      // Above the field, never below: that is the send row and keyboard.
      ComposerSuggestions(
        kind: _autocomplete.query?.kind,
        suggestions: _autocomplete.suggestions,
        selected: _autocomplete.selected,
        onPick: _acceptTap,
        onHover: _autocomplete.select,
      ),
      Padding(
        padding: const EdgeInsets.only(left: 4, bottom: 2),
        child: TypingIndicator(channelId: widget.channelId),
      ),
      ComposerActionBar(
        touch: touch,
        controller: widget.controller,
        focusNode: _focus,
        channelId: widget.channelId,
        channelName: widget.channelName,
        hasText: _stats.hasText,
        canSend: _gate.canSend || _queuesSend,
        sendBlockedReason: attachmentSendBlockReason(_attachments),
        canRecord: _gate.canRecord,
        onVoiceSent: _sendVoice,
        onVoiceTake: _takeVoiceSend,
        onSend: _send,
        onTyping: _onTyping,
        onOpenActions: _openActions,
        onLaunchApps: _apps.isEmpty && !_hasPanels
            ? null
            : () => _actions.launchApps(widget.channelId, _reportCommandError),
        onPickFile: _actions.pickFileFromButton,
        onSendPressed: _sendFromButton,
        onInsertCode: _insertCodeFence,
        onPickEmoji: _pickEmoji,
        gifSearchEnabled: _gifSearchEnabled,
        onInsertEmoji: _insertPickedEmoji,
        onStageGif: _actions.stageGif,
        pickerController: _pickerController,
      ),
    ],
  );
}
