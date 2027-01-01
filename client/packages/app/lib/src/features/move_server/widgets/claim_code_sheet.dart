// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Both ends of the one-time code for an account copied from Discord: an
/// administrator issues it, and the person behind the account spends it.
/// For somebody who cannot link their Discord account.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../members/providers/avatar_subject.dart';
import '../../../api_failure.dart';
import '../../../format.dart';
import '../../../widgets/labeled_field.dart';
import '../../auth/widgets/reauth_sheet.dart';
import '../../members/widgets/one_time_code_sheet.dart';
import '../../members/widgets/user_avatar.dart';
import '../providers/move_server.dart';
import '../providers/move_server_words.dart';

const _maxPasteChars = 128;

/// Asks for the administrator's password, then shows the code for [profile].
Future<void> showIssueClaimCodeSheet(
  BuildContext context, {
  required api.UserProfile profile,
}) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final title = 'Claim code for ${profile.displayName}';
  api.ResetCodeIssued? issued;
  final proved = await showReauthSheet(
    context,
    title: title,
    description: [
      if (usernameElsewhere(profile) case final name?)
        'They are $name on ${originOf(profile).label}.',
      'Whoever uses the code becomes the author of their messages, for good.',
    ].join(' '),
    submitLabel: 'Generate code',
    onSubmit: (password, _) async {
      try {
        issued = await container
            .read(moveServerActionsProvider)
            .issueClaimCode(profile.id, password: password);
        return null;
      } on api.ApiException catch (e, stack) {
        api.reportFailure(api.LogTag.ui, 'issue a claim code', e, stack);
        return reauthFailure(e, 'issue a claim code');
      }
    },
  );
  final code = issued;
  if (proved != true || code == null || !context.mounted) return;
  await showOneTimeCodeSheet(
    context,
    title: title,
    issued: code,
    lastsDays: true,
    whenSpent: 'They enter it under $connectionsPlace.',
  );
}

/// Where a member types the code they were given.
Future<void> showClaimAccountSheet(BuildContext context) =>
    showAppSheet<void>(context, builder: (_) => const _ClaimSheet());

class _ClaimSheet extends ConsumerStatefulWidget {
  const _ClaimSheet();

  @override
  ConsumerState<_ClaimSheet> createState() => _ClaimSheetState();
}

class _ClaimSheetState extends ConsumerState<_ClaimSheet> {
  final _code = TextEditingController();
  final _codeFocus = FocusNode();
  bool _busy = false;
  String? _refused;
  String? _failure;

  /// Whose account it is, and the code that said so: a claim cannot be taken
  /// back, so it only ever goes to the account that was shown.
  ({String code, api.DiscordClaimPreview account})? _found;
  api.DiscordClaim? _claimed;

  @override
  void dispose() {
    _code.dispose();
    _codeFocus.dispose();
    super.dispose();
  }

  /// Runs one of the two requests; a refusal goes under the code, which is
  /// where another one is typed.
  Future<void> _ask(
    String what,
    Future<void> Function(MoveServerActions actions) request,
  ) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _refused = null;
      _failure = null;
    });
    String? refused;
    String? failure;
    try {
      await request(ref.read(moveServerActionsProvider));
    } on Object catch (error, stack) {
      final said = reportFailureSentence(api.LogTag.ui, what, error, stack);
      switch (error) {
        case api.NotFoundException():
          refused =
              'That code is not right, was used already or has run out. '
              'An administrator can give you a new one.';
        case api.BadRequestException() ||
            api.ConflictException() ||
            api.ForbiddenException():
          refused = sentenceCase((error as api.ApiException).message);
        default:
          failure = said;
      }
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _refused = refused;
      _failure = failure;
      if (refused != null) _found = null;
    });
    // Disabled for the request, the field lost the focus, and another code is typed there.
    if (refused != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _codeFocus.requestFocus();
      });
    }
  }

  Future<void> _lookUp() async {
    final code = _code.text.trim();
    if (code.isEmpty) return;
    await _ask('look up the code', (actions) async {
      _found = (code: code, account: await actions.lookUpClaim(code));
    });
  }

  Future<void> _claim(String code) => _ask(
    'claim the account',
    (actions) async => _claimed = await actions.claim(code),
  );

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: EdgeInsets.fromLTRB(
      AppSpacing.s16,
      0,
      AppSpacing.s16,
      AppSpacing.s16 + MediaQuery.viewInsetsOf(context).bottom,
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: switch ((_claimed, _found)) {
        (final claimed?, _) => _done(claimed),
        (_, (:final code, :final account)?) => _question(code, account),
        _ => _form(),
      },
    ),
  );

  List<Widget> _form() => [
    const AppSheetHeader(
      'Claim your old account',
      padding: EdgeInsets.only(bottom: AppSpacing.s12),
    ),
    LabeledField(
      label: 'Claim code',
      helper: 'An administrator of this Space gives it to you.',
      child: AppInput(
        key: const Key('claim-code-field'),
        controller: _code,
        focusNode: _codeFocus,
        maxLength: _maxPasteChars,
        counterNearLimit: false,
        autofocus: true,
        autocorrect: false,
        enabled: !_busy,
        mono: true,
        semanticLabel: 'Claim code',
        errorText: _refused,
        onChanged: (_) => setState(() => _refused = null),
        onSubmitted: (_) => _lookUp(),
      ),
    ),
    ..._failed(),
    const SizedBox(height: AppSpacing.s12),
    AppButton(
      label: 'Look it up',
      variant: AppButtonVariant.primary,
      full: true,
      busy: _busy,
      disabled: _code.text.trim().isEmpty,
      onPressed: _lookUp,
    ),
  ];

  List<Widget> _failed() => [
    if (_failure case final failure?) ...[
      const SizedBox(height: AppSpacing.s8),
      AppErrorState(
        message: failure,
        onDismiss: () => setState(() => _failure = null),
      ),
    ],
  ];

  /// Whose account it is, before the one step nobody can take back.
  List<Widget> _question(String code, api.DiscordClaimPreview found) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return [
      const AppSheetHeader(
        'Is this you?',
        padding: EdgeInsets.only(bottom: AppSpacing.s12),
      ),
      Row(
        spacing: AppSpacing.s12,
        children: [
          UserAvatar.known(
            userId: found.userId,
            name: found.displayName,
            avatarUpdatedAt: found.avatarUpdatedAt,
            subject: AvatarSubject.person,
            size: AppAvatarSize.s40,
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  found.displayName,
                  style: AppText.body.copyWith(
                    color: tokens.textPrimary,
                    fontWeight: AppWeights.semi,
                  ),
                ),
                Text(
                  countOf(found.messages, 'message', 'messages'),
                  style: AppText.caption.copyWith(color: tokens.textSecondary),
                ),
              ],
            ),
          ),
        ],
      ),
      const SizedBox(height: AppSpacing.s12),
      Text(
        'Their messages become yours for good. This cannot be undone.',
        style: AppText.ui.copyWith(color: tokens.textSecondary),
      ),
      ..._failed(),
      const SizedBox(height: AppSpacing.s16),
      Row(
        spacing: AppSpacing.s8,
        children: [
          Expanded(
            child: AppButton(
              label: 'Not me',
              variant: AppButtonVariant.ghost,
              full: true,
              disabled: _busy,
              onPressed: () => setState(() => _found = null),
            ),
          ),
          Expanded(
            child: AppButton(
              label: 'Claim',
              semanticLabel: 'Claim the account of ${found.displayName}',
              variant: AppButtonVariant.primary,
              full: true,
              busy: _busy,
              onPressed: () => _claim(code),
            ),
          ),
        ],
      ),
    ];
  }

  List<Widget> _done(api.DiscordClaim claimed) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final words = AppText.ui.copyWith(color: tokens.textSecondary);
    return [
      const AppSheetHeader(
        'Your old messages are back',
        padding: EdgeInsets.only(bottom: AppSpacing.s12),
      ),
      Text(
        '${countOf(claimed.messages, 'message', 'messages')} by '
        '${claimed.displayName} '
        '${claimed.messages == 1 ? 'is' : 'are'} yours now. You sign in as before; any nickname and roles from '
        'there were copied, and the picture if you had none.',
        style: words,
      ),
      if (claimed.heldBack.isNotEmpty) ...[
        const SizedBox(height: AppSpacing.s8),
        Text(
          'An administrator still has to give you: '
          '${claimed.heldBack.join(', ')}.',
          style: words,
        ),
      ],
      const SizedBox(height: AppSpacing.s16),
      AppButton(
        label: 'Done',
        variant: AppButtonVariant.primary,
        full: true,
        onPressed: () => Navigator.of(context).pop(),
      ),
    ];
  }
}
