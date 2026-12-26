// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The sheet that finishes a link with the code the browser
/// page shows, for when its "Open slim-m" button does not reach the app.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/labeled_field.dart';
import '../providers/discord_link_finish.dart';
import '../providers/link_finish.dart';
import '../providers/slack_link_finish.dart';
import '../providers/steam_link_finish.dart';

const _maxPasteChars = 128;

/// Opens the code prompt.
Future<void> showDiscordLinkCodeSheet(BuildContext context) =>
    showAppSheet<void>(
      context,
      builder: (_) => _LinkCodeSheet(
        service: 'Discord',
        finisher: (ref) => ref.read(discordLinkFinisherProvider),
      ),
    );

/// Opens the code prompt for a Slack link.
Future<void> showSlackLinkCodeSheet(BuildContext context) => showAppSheet<void>(
  context,
  builder: (_) => _LinkCodeSheet(
    service: 'Slack',
    finisher: (ref) => ref.read(slackLinkFinisherProvider),
  ),
);

/// Opens the code prompt for a Steam link.
Future<void> showSteamLinkCodeSheet(BuildContext context) => showAppSheet<void>(
  context,
  builder: (_) => _LinkCodeSheet(
    service: 'Steam',
    finisher: (ref) => ref.read(steamLinkFinisherProvider),
  ),
);

class _LinkCodeSheet extends ConsumerStatefulWidget {
  const _LinkCodeSheet({required this.service, required this.finisher});

  final String service;
  final LinkFinisher Function(WidgetRef ref) finisher;

  @override
  ConsumerState<_LinkCodeSheet> createState() => _LinkCodeSheetState();
}

class _LinkCodeSheetState extends ConsumerState<_LinkCodeSheet> {
  final _code = TextEditingController();
  bool _busy = false;
  LinkFailure? _failure;

  /// A refused or unreadable code shows under the field; anything else stays a boxed error.
  String? get _codeError =>
      _failure != null && _failure!.aboutCode ? _failure!.message : null;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final finisher = widget.finisher(ref);
    setState(() {
      _busy = true;
      _failure = null;
    });
    final failure = await finisher.complete(_code.text);
    if (!mounted) return;
    if (failure == null) {
      dismissAppSheet<void>(context);
      return;
    }
    setState(() {
      _busy = false;
      _failure = failure;
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      key: ValueKey('${widget.service.toLowerCase()}-link-code-sheet'),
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
          Row(
            children: [
              Expanded(
                child: Text(
                  'Finish linking ${widget.service}',
                  style: AppText.heading.copyWith(
                    color: tokens.textPrimary,
                    fontWeight: AppWeights.semi,
                  ),
                ),
              ),
              AppIconButton(
                icon: AppIcons.dismiss,
                semanticLabel: 'Close',
                tooltip: 'Close',
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.s8),
          LabeledField(
            label: 'Link code',
            helper: 'Shown on the page ${widget.service} sent you back to.',
            child: AppInput(
              key: ValueKey('${widget.service.toLowerCase()}-link-code-field'),
              controller: _code,
              maxLength: _maxPasteChars,
              counterNearLimit: false,
              autofocus: true,
              autocorrect: false,
              mono: true,
              semanticLabel: '${widget.service} link code',
              errorText: _codeError,
              onChanged: (_) {
                if (_codeError != null) setState(() => _failure = null);
              },
              onSubmitted: (_) => _busy ? null : _submit(),
            ),
          ),
          if (_failure case final failure? when !failure.aboutCode) ...[
            const SizedBox(height: AppSpacing.s8),
            AppErrorState(message: failure.message),
          ],
          const SizedBox(height: AppSpacing.s12),
          AppButton(
            label: _busy ? 'Linking...' : 'Link',
            variant: AppButtonVariant.primary,
            full: true,
            disabled: _busy,
            onPressed: _submit,
          ),
        ],
      ),
    );
  }
}
