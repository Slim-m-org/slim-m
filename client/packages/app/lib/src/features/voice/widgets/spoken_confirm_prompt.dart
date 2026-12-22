// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The card a spoken "kick" or "timeout" opens (decision 0113): the people the
/// heard name could mean, with nobody chosen, and the one button that acts.
///
/// It is a top card at every width (desktop-vs-mobile.md rule 7). It never
/// raises the window and never takes focus: F6 moves focus to Cancel, so a
/// game's keys and a half-typed message are never caught by it.
library;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/platform.dart' show isDesktopHost;

import '../providers/spoken_confirm.dart';
import 'spoken_confirm_row.dart';

/// Words for a timeout length: "5 minutes", "1 hour".
String spokenLengthWords(Duration length) {
  final minutes = length.inMinutes;
  if (length.inSeconds % 3600 == 0 && minutes > 0) {
    final hours = minutes ~/ 60;
    return hours == 1 ? '1 hour' : '$hours hours';
  }
  if (length.inSeconds % 60 == 0 && minutes > 0) {
    return minutes == 1 ? '1 minute' : '$minutes minutes';
  }
  final seconds = length.inSeconds;
  return seconds == 1 ? '1 second' : '$seconds seconds';
}

class SpokenConfirmPrompt extends ConsumerWidget {
  const SpokenConfirmPrompt({super.key});

  static const cardKey = Key('spoken-confirm-card');
  static const cancelKey = Key('spoken-confirm-cancel');
  static const actionKey = Key('spoken-confirm-action');
  static const noticeKey = Key('spoken-confirm-notice');
  static const retryKey = Key('spoken-confirm-retry');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final open = ref.watch(spokenConfirmProvider.select((s) => s.request));
    if (open == null || ref.watch(spokenConfirmHeldProvider)) {
      return const SizedBox.shrink();
    }
    return Material(
      type: MaterialType.transparency,
      child: Overlay(
        initialEntries: [
          // The entry's builder runs once, so the surface watches for itself.
          OverlayEntry(builder: (context) => const _Surface()),
        ],
      ),
    );
  }
}

class _Surface extends ConsumerWidget {
  const _Surface();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(spokenConfirmProvider);
    final request = state.request;
    if (request == null) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Align(
        alignment: Alignment.topCenter,
        child: SafeArea(
          minimum: const EdgeInsets.all(AppSpacing.s12),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: AppFadeIn(
              key: ValueKey('spoken-confirm-${state.serial}'),
              child: request.candidates.isEmpty
                  ? _Notice(request: request)
                  : _Card(request: request, state: state),
            ),
          ),
        ),
      ),
    );
  }
}

class _Shell extends StatelessWidget {
  const _Shell({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.surfaceRaised,
        borderRadius: BorderRadius.circular(AppRadii.card),
        border: Border.all(color: tokens.borderSubtle),
        boxShadow: AppShadows.canvasTile,
      ),
      child: child,
    );
  }
}

String _spoken(api.VoiceCommandConfirm request) {
  final verb = request.action == api.VoiceCommandAction.eject
      ? 'kick'
      : 'timeout';
  return '$verb ${request.heard}';
}

class _Notice extends ConsumerWidget {
  const _Notice({required this.request});

  final api.VoiceCommandConfirm request;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return _Shell(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.s16),
        child: Row(
          children: [
            Icon(AppIcons.shield, color: tokens.textSecondary),
            const SizedBox(width: AppSpacing.s8),
            Expanded(
              child: Semantics(
                liveRegion: true,
                child: Text(
                  'No one called "${request.heard}" in this call.',
                  key: SpokenConfirmPrompt.noticeKey,
                  style: AppText.body.copyWith(color: tokens.textPrimary),
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.s8),
            AppButton(
              label: 'Close',
              variant: AppButtonVariant.ghost,
              onPressed: ref.read(spokenConfirmProvider.notifier).close,
            ),
          ],
        ),
      ),
    );
  }
}

class _Card extends ConsumerStatefulWidget {
  const _Card({required this.request, required this.state});

  final api.VoiceCommandConfirm request;
  final SpokenConfirmState state;

  @override
  ConsumerState<_Card> createState() => _CardState();
}

class _CardState extends ConsumerState<_Card> {
  final _scope = FocusScopeNode(debugLabel: 'spoken-confirm');
  final _cancel = FocusNode(debugLabel: 'spoken-confirm-cancel');
  static _CardState? _live;

  FocusNode? _before;
  bool _handedOff = false;
  bool _hovered = false;
  late final SpokenConfirmController _controller = ref.read(
    spokenConfirmProvider.notifier,
  );

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
    _scope.addListener(_syncEngaged);
    FocusManager.instance.addListener(_trackOutside);
    _trackOutside();
    _takeFocusFromReplaced();
  }

  /// Remembers the last place focus was outside the card, however it got in.
  void _trackOutside() {
    final focus = FocusManager.instance.primaryFocus;
    if (focus == null || focus.context == null || _scope.hasFocus) return;
    _before = focus;
  }

  /// Cancel when it is drawn, otherwise the first control left in the card.
  void _focusAnswer() {
    if (_cancel.parent != null) {
      _cancel.requestFocus();
    } else {
      final first = ReadingOrderTraversalPolicy().findFirstFocus(_scope);
      (first ?? _scope).requestFocus();
    }
  }

  /// A replaced card that held focus passes it, and the place to give back, on.
  void _takeFocusFromReplaced() {
    final old = _live;
    _live = this;
    if (old == null || old == this || !old._scope.hasFocus) return;
    old._handedOff = true;
    _before = old._before;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusAnswer();
    });
  }

  @override
  void deactivate() {
    final before = _before;
    if (!_handedOff &&
        _scope.hasFocus &&
        before != null &&
        before.context != null) {
      before.requestFocus();
    }
    super.deactivate();
  }

  @override
  void dispose() {
    if (_live == this) _live = null;
    HardwareKeyboard.instance.removeHandler(_onKey);
    FocusManager.instance.removeListener(_trackOutside);
    _scope.removeListener(_syncEngaged);
    _controller.setEngaged(false);
    _scope.dispose();
    _cancel.dispose();
    super.dispose();
  }

  bool _onKey(KeyEvent event) {
    if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.f6) {
      return false;
    }
    _focusAnswer();
    return true;
  }

  void _syncEngaged() => _controller.setEngaged(_hovered || _scope.hasFocus);

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final request = widget.request;
    final state = widget.state;
    _controller.setAccessible(MediaQuery.accessibleNavigationOf(context));
    final eject = request.action == api.VoiceCommandAction.eject;
    final length = request.duration ?? const Duration(minutes: 5);
    final title = eject
        ? 'Eject from this call?'
        : 'Time out for ${spokenLengthWords(length)}?';
    final body = eject
        ? 'They can rejoin.'
        : 'They leave the call and cannot write or join calls in this Space '
              'until it ends. You can lift it from their profile.';
    final chosen = request.candidates
        .where((c) => c.userId == state.chosen)
        .firstOrNull;
    final verb = eject ? 'Eject' : 'Time out';
    return TextFieldTapRegion(
      child: MouseRegion(
        onEnter: (_) {
          _hovered = true;
          _syncEngaged();
        },
        onExit: (_) {
          _hovered = false;
          _syncEngaged();
        },
        child: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.escape): _controller.close,
          },
          child: FocusScope(
            node: _scope,
            child: FocusTraversalGroup(
              child: _Shell(
                child: Padding(
                  key: SpokenConfirmPrompt.cardKey,
                  padding: const EdgeInsets.all(AppSpacing.s16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Flexible(
                        child: SingleChildScrollView(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                children: [
                                  Icon(AppIcons.shield, color: tokens.accent),
                                  const SizedBox(width: AppSpacing.s8),
                                  Expanded(
                                    child: Semantics(
                                      liveRegion: true,
                                      child: Text(
                                        title,
                                        style: AppText.body.copyWith(
                                          color: tokens.textPrimary,
                                          fontWeight: AppWeights.semi,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: AppSpacing.s4),
                              Text(
                                'Your microphone heard "${_spoken(request)}".',
                                style: AppText.caption.copyWith(
                                  color: tokens.textSecondary,
                                ),
                              ),
                              const SizedBox(height: AppSpacing.s8),
                              for (final person in request.candidates)
                                SpokenConfirmRow(
                                  person: person,
                                  action: request.action,
                                  chosen: person.userId == state.chosen,
                                  onChoose: () =>
                                      _controller.choose(person.userId),
                                ),
                              if (request.more)
                                Padding(
                                  padding: const EdgeInsets.only(
                                    top: AppSpacing.s8,
                                  ),
                                  child: Text(
                                    'More people match. Open a profile to act on '
                                    'someone else.',
                                    style: AppText.caption.copyWith(
                                      color: tokens.textSecondary,
                                    ),
                                  ),
                                ),
                              const SizedBox(height: AppSpacing.s8),
                              Text(
                                body,
                                style: AppText.body.copyWith(
                                  color: tokens.textPrimary,
                                ),
                              ),
                              if ((kIsWeb || isDesktopHost) &&
                                  !AppTouchTargets.of(context))
                                Padding(
                                  padding: const EdgeInsets.only(
                                    top: AppSpacing.s8,
                                  ),
                                  child: Text(
                                    'F6 to answer',
                                    style: AppText.caption.copyWith(
                                      color: tokens.textSecondary,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                      if (state.error case final error?) ...[
                        const SizedBox(height: AppSpacing.s8),
                        AppErrorState(
                          message: error,
                          retryLabel: 'Try again',
                          onRetry: _controller.retry,
                          dismissLabel: 'Close',
                          onDismiss: _controller.close,
                        ),
                      ],
                      if (state.error == null) ...[
                        const SizedBox(height: AppSpacing.s12),
                        Row(
                          children: [
                            const Spacer(),
                            AppButton(
                              key: SpokenConfirmPrompt.cancelKey,
                              label: 'Cancel',
                              variant: AppButtonVariant.ghost,
                              focusNode: _cancel,
                              onPressed: _controller.close,
                            ),
                            const SizedBox(width: AppSpacing.s8),
                            AppButton(
                              key: SpokenConfirmPrompt.actionKey,
                              label: verb,
                              variant: AppButtonVariant.danger,
                              busy: state.busy,
                              disabled: chosen == null,
                              semanticLabel: chosen == null
                                  ? verb
                                  : '$verb ${chosen.displayName}, '
                                        '@${chosen.username}',
                              onPressed: _controller.submit,
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
