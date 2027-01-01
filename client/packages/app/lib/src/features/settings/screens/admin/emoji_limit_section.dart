// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The custom emoji limit, below the list it counts.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show SlimmApiSpace;
import 'package:slimm_design_system/design_system.dart';

import '../../../../providers/providers.dart';
import '../../../../widgets/load_error_block.dart';
import '../../../../widgets/run_guarded.dart';
import '../../../emoji/providers/space_emoji_provider.dart';
import '../../providers/emoji_limit.dart';
import '../../widgets/settings_draft_guard.dart';
import '../../widgets/settings_save_bar.dart';
import '../../widgets/settings_save_feedback.dart';
import '../../widgets/settings_section_header.dart';

/// What the limit means for the count as it stands, one short sentence.
String emojiLimitNote({required int limit, required int count}) {
  if (limit <= 0) return 'Empty means no limit.';
  if (count > limit) {
    return 'Nothing is removed, but adding waits until below the limit.';
  }
  if (count == limit) return 'Limit reached, so delete one or raise it to add.';
  return 'Empty means no limit.';
}

class EmojiLimitSection extends ConsumerStatefulWidget {
  const EmojiLimitSection({super.key});

  @override
  ConsumerState<EmojiLimitSection> createState() => _EmojiLimitSectionState();
}

class _EmojiLimitSectionState extends ConsumerState<EmojiLimitSection>
    with GuardedActionState<EmojiLimitSection> {
  final _input = TextEditingController();
  int? _shown;
  int? _sent;
  bool _saving = false;
  int _saved = 0;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  int get _typed => int.tryParse(_input.text) ?? 0;

  Future<void> _save() async {
    final limit = _typed;
    if (_saving || limit == _shown) return;
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() => _saving = true);
    final ok = await guard(
      whatFailed: 'change the custom emoji limit',
      action: () => container.read(apiProvider).setSpaceEmojiLimit(limit),
    );
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (!ok) return;
      _sent = limit;
      _saved++;
    });
    if (ok) container.invalidate(customEmojiLimitProvider);
  }

  void _discard() => setState(() {
    _input.text = _textOf(_shown ?? 0);
    clearActionError();
  });

  static String _textOf(int limit) => limit == 0 ? '' : '$limit';

  /// Takes the served value into the field, unless somebody is typing another.
  void _follow(int? served) {
    if (served == null || served == _shown) return;
    if (_shown == null || _typed == _shown) {
      _input.text = _textOf(served);
    }
    _shown = served;
  }

  @override
  Widget build(BuildContext context) {
    final limit = ref.watch(customEmojiLimitProvider);
    final count = ref.watch(spaceEmojiProvider).length;
    if (limit.hasValue && limit.value == null) return const SizedBox.shrink();
    _follow(limit.valueOrNull);
    final served = _shown;
    final isDirty = served != null && _typed != served && _typed != _sent;

    return DraftLeaveScope(
      dirty: isDirty,
      saving: _saving,
      child: _card(limit, count, isDirty: isDirty),
    );
  }

  Widget _card(AsyncValue<int?> limit, int count, {required bool isDirty}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionCard(
          title: 'Custom emoji limit',
          children: [
            if (_shown case final served?)
              SettingsCardBlock(
                children: [
                  AppInput(
                    key: const ValueKey('emoji-limit-field'),
                    controller: _input,
                    placeholder: 'No limit',
                    semanticLabel: 'Custom emoji limit',
                    helperText: emojiLimitNote(limit: served, count: count),
                    keyboardType: TextInputType.number,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(9),
                    ],
                    onChanged: (_) => setState(() {}),
                    onSubmitted: (_) => _save(),
                  ),
                ],
              )
            else if (limit.hasError)
              LoadErrorBlock(
                message: 'Could not load the emoji limit.',
                onRetry: () => ref.invalidate(customEmojiLimitProvider),
              ),
          ],
        ),
        if (isDirty) ...[
          const SizedBox(height: AppSpacing.s8),
          SettingsSaveBar(
            changeCount: 1,
            saving: _saving,
            onDiscard: _discard,
            onSave: _save,
          ),
        ],
        SettingsSaveFeedback(
          tick: _saved,
          error: actionError,
          onDismissError: clearActionError,
        ),
      ],
    );
  }
}
