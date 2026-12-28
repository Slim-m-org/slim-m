// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What an encrypted call is, who is in it, and the words to compare: a popover
/// on a wide window, a sheet on a compact one (desktop-vs-mobile.md, rule 3).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/anchored_popover_or_sheet.dart';
import '../providers/call_check_words.dart';
import '../providers/call_privacy.dart';
import 'call_people_names.dart';

const callEncryptedTitle = 'Encrypted call';
const callEncryptedMeaning =
    'Only the people in this call can hear and see it.';
const callListWarningTitle = 'Not everybody sees the same people in this call';
const callCheckWordsKey = Key('call-check-words');

const double _popoverWidth = 320;

Future<void> showCallPrivacyDetails(
  BuildContext anchor, {
  required String channelId,
}) => showAnchoredPopoverOrSheet<void>(
  anchor,
  semanticLabel: callEncryptedTitle,
  sheetScrolls: true,
  sheetBuilder: (_) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(
      AppSpacing.s16,
      AppSpacing.s8,
      AppSpacing.s16,
      AppSpacing.s16,
    ),
    child: CallPrivacyDetails(channelId: channelId),
  ),
  popoverBuilder: (_) => AppMenu(
    width: _popoverWidth,
    padding: const EdgeInsets.all(AppSpacing.s16),
    children: [CallPrivacyDetails(channelId: channelId)],
  ),
);

class CallPrivacyDetails extends ConsumerWidget {
  const CallPrivacyDetails({super.key, required this.channelId});

  final String channelId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final privacy = ref.watch(channelCallPrivacyProvider(channelId));
    final caption = AppText.caption.copyWith(color: tokens.textSecondary);
    if (!privacy.isEncrypted) return Text('The call ended.', style: caption);
    final names = watchCallNames(ref, privacy.people);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: AppSpacing.s16,
      children: [
        if (privacy.hasListWarning)
          _ListWarning(names: watchCallNames(ref, privacy.seeOthers))
        else
          const _Meaning(),
        _Section(
          title: 'In this call (${names.length + 1})',
          child: Text(
            ['You', ...names].join(', '),
            style: AppText.ui.copyWith(color: tokens.textPrimary),
          ),
        ),
        if (ref.watch(showsCheckWordsProvider))
          const _Section(
            title: 'Check words',
            note: 'Read them aloud: everybody should have the same words.',
            child: _CheckWords(),
          ),
        Text(
          'The server still sees who is here and who speaks. '
          'Chat, reactions, canvas, games and sounds are not encrypted.',
          style: caption,
        ),
        Text(
          'Bots, captions and transcripts do not work in encrypted calls.',
          style: caption,
        ),
      ],
    );
  }
}

class _Meaning extends StatelessWidget {
  const _Meaning();

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return _Lead(
      icon: AppIcons.callEncrypted,
      color: tokens.textPrimary,
      title: callEncryptedTitle,
      lines: const [callEncryptedMeaning],
    );
  }
}

/// Takes the place of the promise, which nobody can make while the lists differ.
class _ListWarning extends StatelessWidget {
  const _ListWarning({required this.names});

  final List<String> names;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final sees = names.length == 1 ? 'sees' : 'see';
    return _Lead(
      icon: AppIcons.warning,
      color: tokens.dangerText,
      title: callListWarningTitle,
      lines: [
        '${namesInSentence(names)} $sees other people here than you do.',
        'Ask who they see, and leave if a name is wrong.',
      ],
    );
  }
}

class _Lead extends StatelessWidget {
  const _Lead({
    required this.icon,
    required this.color,
    required this.title,
    required this.lines,
  });

  final IconData icon;
  final Color color;
  final String title;
  final List<String> lines;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: AppSpacing.s8,
      children: [
        Icon(icon, size: AppSizes.icon16, color: color),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: AppSpacing.s4,
            children: [
              Semantics(
                header: true,
                child: Text(
                  title,
                  style: AppText.ui.copyWith(
                    color: color,
                    fontWeight: AppWeights.semi,
                  ),
                ),
              ),
              for (final line in lines)
                Text(
                  line,
                  style: AppText.ui.copyWith(color: tokens.textPrimary),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.child, this.note});

  final String title;
  final String? note;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final caption = AppText.caption.copyWith(color: tokens.textSecondary);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(
            title,
            style: caption.copyWith(fontWeight: AppWeights.medium),
          ),
        ),
        const SizedBox(height: AppSpacing.s4),
        child,
        if (note case final note?) ...[
          const SizedBox(height: AppSpacing.s8),
          Text(note, style: caption),
        ],
      ],
    );
  }
}

/// Eight words in two columns, numbered down so that everybody reads them in the same order.
class _CheckWords extends ConsumerWidget {
  const _CheckWords();

  static const _rows = 4;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final made = ref.watch(callCheckWordsProvider);
    final words = made.valueOrNull ?? const <String>[];
    final hasWords = words.length == 2 * _rows;
    Widget word(int i) => Row(
      children: [
        SizedBox(
          width: MediaQuery.textScalerOf(context).scale(AppSpacing.s20),
          child: Text(
            '${i + 1}',
            style: AppText.caption.copyWith(color: tokens.textSecondary),
          ),
        ),
        Expanded(
          child: Text(
            hasWords ? words[i] : '',
            style: AppText.body.copyWith(
              color: tokens.textPrimary,
              fontWeight: AppWeights.medium,
            ),
          ),
        ),
      ],
    );
    return Semantics(
      key: callCheckWordsKey,
      container: true,
      label: made.hasError
          ? null
          : hasWords
          ? words.join(', ')
          : 'Making the words',
      excludeSemantics: !made.hasError,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: tokens.surfaceSunken,
          borderRadius: BorderRadius.circular(AppRadii.control),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.s12,
            vertical: AppSpacing.s8,
          ),
          child: made.hasError
              ? Text(
                  'The words could not be made.',
                  style: AppText.caption.copyWith(color: tokens.textSecondary),
                )
              : Row(
                  spacing: AppSpacing.s12,
                  children: [
                    for (var column = 0; column < 2; column++)
                      Expanded(
                        child: Column(
                          spacing: AppSpacing.s4,
                          children: [
                            for (var row = 0; row < _rows; row++)
                              word(column * _rows + row),
                          ],
                        ),
                      ),
                  ],
                ),
        ),
      ),
    );
  }
}
