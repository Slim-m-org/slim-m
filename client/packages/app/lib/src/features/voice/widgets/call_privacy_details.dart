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
const callListWarningTitle = 'Not everybody sees the same people';
const callNotEncryptedLabel = 'What is not encrypted';
const callCheckWordsKey = Key('call-check-words');

/// Wide enough for five ordinary words in one line.
const double _popoverWidth = 360;

Future<void> showCallPrivacyDetails(
  BuildContext anchor, {
  required String channelId,
}) => showAnchoredPopoverOrSheet<void>(
  anchor,
  semanticLabel: callEncryptedTitle,
  sheetScrolls: true,
  sheetBuilder: (_) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(
      AppSpacing.s8,
      AppSpacing.s8,
      AppSpacing.s8,
      AppSpacing.s16,
    ),
    child: CallPrivacyDetails(channelId: channelId),
  ),
  popoverBuilder: (_) => AppMenu(
    width: _popoverWidth,
    padding: const EdgeInsets.symmetric(
      horizontal: AppSpacing.s8,
      vertical: AppSpacing.s16,
    ),
    children: [CallPrivacyDetails(channelId: channelId)],
  ),
);

/// The other half of the edge, inside the one row that can be pressed, so its highlight has room.
const _inset = EdgeInsets.symmetric(horizontal: AppSpacing.s8);

class CallPrivacyDetails extends ConsumerWidget {
  const CallPrivacyDetails({super.key, required this.channelId});

  final String channelId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final privacy = ref.watch(channelCallPrivacyProvider(channelId));
    if (!privacy.isEncrypted) {
      return Padding(
        padding: _inset,
        child: Text(
          'The call ended.',
          style: AppText.caption.copyWith(color: tokens.textSecondary),
        ),
      );
    }
    if (privacy.hasListWarning) {
      return _Lead(
        icon: AppIcons.warning,
        color: tokens.dangerText,
        title: callListWarningTitle,
        line: _whatToDo(watchCallNames(ref, privacy.seeOthers)),
      );
    }
    final names = watchCallNames(ref, privacy.people);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Lead(
          icon: AppIcons.callEncrypted,
          color: tokens.textPrimary,
          title: callEncryptedTitle,
          line: callEncryptedMeaning,
        ),
        const SizedBox(height: AppSpacing.s16),
        _Labelled(
          label: 'In this call (${names.length + 1})',
          child: Text(
            ['You', ...names].join(', '),
            style: AppText.ui.copyWith(color: tokens.textPrimary),
          ),
        ),
        if (ref.watch(showsCheckWordsProvider)) ...[
          const SizedBox(height: AppSpacing.s16),
          const _Labelled(
            label: 'Everybody should have the same words',
            child: _CheckWords(),
          ),
        ],
        const SizedBox(height: AppSpacing.s8),
        const _NotEncrypted(),
      ],
    );
  }

  /// Whom to ask, as long as that is a name or two and not a crowd.
  static String _whatToDo(List<String> names) {
    final whom = names.length > 2 ? 'the others' : namesInSentence(names);
    return 'Ask $whom who they see. Leave if a name is wrong.';
  }
}

/// The sign, its title, and one line under both at the same edge.
class _Lead extends StatelessWidget {
  const _Lead({
    required this.icon,
    required this.color,
    required this.title,
    required this.line,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String line;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      padding: _inset,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: AppSpacing.s4,
        children: [
          Row(
            spacing: AppSpacing.s8,
            children: [
              Icon(icon, size: AppSizes.icon16, color: color),
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    title,
                    style: AppText.ui.copyWith(
                      color: color,
                      fontWeight: AppWeights.semi,
                    ),
                  ),
                ),
              ),
            ],
          ),
          Text(line, style: AppText.ui.copyWith(color: tokens.textPrimary)),
        ],
      ),
    );
  }
}

/// A label over what it names, read out as one.
class _Labelled extends StatelessWidget {
  const _Labelled({required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return MergeSemantics(
      child: Padding(
        padding: _inset,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: AppSpacing.s4,
          children: [
            Text(
              label,
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
            child,
          ],
        ),
      ),
    );
  }
}

/// Five words in the type a server's own words have; an empty line until they are certain.
class _CheckWords extends ConsumerWidget {
  const _CheckWords();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final (text, spoken) = ref
        .watch(callCheckWordsProvider)
        .when(
          data: (words) => (words.join(' '), words.join(', ')),
          loading: () => (' ', 'Not ready yet'),
          error: (_, _) => ('No words this time', 'No words this time'),
        );
    return Text(
      text,
      key: callCheckWordsKey,
      semanticsLabel: spoken,
      style: AppText.ui.copyWith(
        color: tokens.textPrimary,
        fontFamily: AppFonts.mono,
      ),
    );
  }
}

/// What the lock does not promise, for whoever asks.
class _NotEncrypted extends StatefulWidget {
  const _NotEncrypted();

  @override
  State<_NotEncrypted> createState() => _NotEncryptedState();
}

class _NotEncryptedState extends State<_NotEncrypted> {
  bool _isOpen = false;

  void _toggle() => setState(() => _isOpen = !_isOpen);

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final caption = AppText.caption.copyWith(color: tokens.textSecondary);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          container: true,
          button: true,
          expanded: _isOpen,
          label: callNotEncryptedLabel,
          excludeSemantics: true,
          onTap: _toggle,
          child: InkWell(
            onTap: _toggle,
            borderRadius: BorderRadius.circular(AppRadii.control),
            child: Container(
              padding: _inset,
              constraints: BoxConstraints(
                minHeight: AppTouchTargets.of(context)
                    ? AppSizes.rowTouch
                    : AppSizes.rowPointer,
              ),
              child: Row(
                children: [
                  Expanded(child: Text(callNotEncryptedLabel, style: caption)),
                  Icon(
                    _isOpen ? AppIcons.chevronDown : AppIcons.chevronRight,
                    size: AppSizes.icon16,
                    color: tokens.textSecondary,
                  ),
                ],
              ),
            ),
          ),
        ),
        if (_isOpen)
          Padding(
            padding: _inset,
            child: Text(
              'Chat, reactions, canvas, games, sounds, and who is here and speaks. '
              'Bots, captions and transcripts do not work.',
              style: caption,
            ),
          ),
      ],
    );
  }
}
