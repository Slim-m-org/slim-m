// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The sheet behind "Invite a friend": the link, who it lets in and for how long, and a way to change both.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../api_failure.dart';
import '../../../invite_link.dart';
import '../../../providers/providers.dart';
import '../../settings/providers/display_preferences.dart';
import '../../settings/widgets/settings_segmented_row.dart';
import '../../settings/widgets/settings_select_row.dart';
import '../providers/invite_terms.dart';
import '../providers/member_actions.dart';
import 'invite_friend.dart';

class InviteFriendSheet extends ConsumerStatefulWidget {
  const InviteFriendSheet({required this.choices, super.key});

  final InviteChoices choices;

  @override
  ConsumerState<InviteFriendSheet> createState() => _InviteFriendSheetState();
}

class _InviteFriendSheetState extends ConsumerState<InviteFriendSheet> {
  final _link = TextEditingController();
  final _handOver = FocusNode();
  late InviteReach _reach = widget.choices.startReach;
  late InviteLength _length = widget.choices.startLength;
  api.Invite? _invite;
  String? _failure;
  bool _copied = false;

  /// Whether a link has been shown yet; only the first one takes the focus.
  bool _offered = false;

  /// Counts requests, so an answer to an earlier choice never shows under a later one.
  int _asked = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_make());
  }

  @override
  void dispose() {
    _link.dispose();
    _handOver.dispose();
    super.dispose();
  }

  Future<void> _make() async {
    final asked = ++_asked;
    setState(() {
      _invite = null;
      _failure = null;
      _copied = false;
      _link.clear();
    });
    final server = ref.read(serverUrlProvider);
    try {
      final invite = await _liveOrNew(ref.read(memberActionsProvider));
      if (!mounted || asked != _asked) return;
      setState(() {
        _invite = invite;
        _link.text = buildInviteLink(server: server, code: invite.code);
      });
      if (!_offered) _focusHandOver();
      _offered = true;
    } on api.ApiException catch (e, stack) {
      final sentence = reportFailureSentence(
        api.LogTag.ui,
        'create the invite',
        e,
        stack,
      );
      if (mounted && asked == _asked) setState(() => _failure = sentence);
    }
  }

  Future<api.Invite> _liveOrNew(MemberActions actions) async {
    final (reach, length, now) = (_reach, _length, DateTime.now());
    Future<api.Invite> ask({required bool reuse}) => actions.createInvite(
      maxUses: reach,
      expiresAt: widget.choices.expiresAt(length, now),
      reuse: reuse,
    );
    final invite = await ask(reuse: true);
    return invitesAsAsked(invite, length, now) ? invite : ask(reuse: false);
  }

  /// Enter hands the link over at once, without a trip through the choices.
  void _focusHandOver() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) _handOver.requestFocus();
  });

  Future<void> _copy() => _handOverBy(
    'copy the invite link',
    () => Clipboard.setData(ClipboardData(text: _link.text)),
    copied: true,
  );

  Future<void> _share() => _handOverBy(
    'share the invite',
    () => ref.read(inviteSharerProvider).share(_link.text),
  );

  Future<void> _handOverBy(
    String what,
    Future<void> Function() act, {
    bool copied = false,
  }) async {
    String? failure;
    try {
      await act();
    } on Exception catch (e, stack) {
      failure = reportFailureSentence(api.LogTag.ui, what, e, stack);
    }
    if (!mounted) return;
    setState(() {
      _failure = failure;
      _copied = copied && failure == null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final canShare = ref.watch(inviteSharerProvider).canShare;
    final ready = _invite != null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const AppSheetHeader('Invite friends'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s16),
          child: _linkAndTerms(context),
        ),
        const SizedBox(height: AppSpacing.s8),
        AppCardRowScope(
          child: Column(
            children: [
              SettingsSegmentedRow<InviteReach>(
                label: 'Who can use it',
                value: _reach,
                choices: [
                  for (final reach in widget.choices.reaches)
                    SettingsChoice(value: reach, label: reachLabel(reach)),
                ],
                onChanged: (reach) {
                  if (reach == _reach) return;
                  _reach = reach;
                  unawaited(_make());
                },
              ),
              SettingsSegmentedRow<InviteLength>(
                label: 'For how long',
                value: _length,
                choices: [
                  for (final length in widget.choices.lengths)
                    SettingsChoice(value: length, label: lengthLabel(length)),
                ],
                onChanged: (length) {
                  if (length == _length) return;
                  _length = length;
                  unawaited(_make());
                },
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(AppSpacing.s16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: AppSpacing.s8,
            children: [
              if (canShare)
                AppButton(
                  label: 'Share link',
                  icon: AppIcons.share,
                  variant: AppButtonVariant.primary,
                  size: AppButtonSize.lg,
                  full: true,
                  disabled: !ready,
                  focusNode: _handOver,
                  onPressed: _share,
                ),
              AppButton(
                label: _copied ? 'Copied' : 'Copy link',
                icon: _copied ? AppIcons.check : AppIcons.copy,
                variant: canShare
                    ? AppButtonVariant.secondary
                    : AppButtonVariant.primary,
                size: AppButtonSize.lg,
                full: true,
                disabled: !ready,
                focusNode: canShare ? null : _handOver,
                onPressed: _copy,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _linkAndTerms(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final invite = _invite;
    final failure = _failure;
    if (failure != null && invite == null) {
      return AppErrorState(message: failure, onRetry: () => unawaited(_make()));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: AppSpacing.s8,
      children: [
        AppInput(
          controller: _link,
          readOnly: true,
          mono: true,
          size: AppInputSize.lg,
          placeholder: 'Making a link',
          semanticLabel: 'Invite link',
        ),
        Semantics(
          liveRegion: true,
          child: Text(
            invite == null
                ? ''
                : inviteSummary(
                    invite,
                    now: DateTime.now(),
                    use24Hour: watchUse24Hour(ref, context),
                    dateLabel: MaterialLocalizations.of(
                      context,
                    ).formatMediumDate,
                  ),
            style: AppText.body.copyWith(color: tokens.textPrimary),
          ),
        ),
        // The link stays above it, to be selected by hand.
        if (failure != null)
          AppErrorState(
            message: failure,
            onDismiss: () => setState(() => _failure = null),
          ),
      ],
    );
  }
}
