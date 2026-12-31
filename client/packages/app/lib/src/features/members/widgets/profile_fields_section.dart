// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Settings > Profile's own pronouns and about fields: `PATCH /me`
/// (`SlimmApi.updateMe`), the same route the display name and status text
/// already ride. Both save on blur, the same convention
/// `MemberProfileNoteField` uses.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../api_failure.dart';
import '../../../hidden_characters.dart';
import '../providers/profile_draft.dart';
import '../../../providers/providers.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/member_actions.dart';

class ProfileFieldsSection extends ConsumerStatefulWidget {
  const ProfileFieldsSection({super.key, this.focusAbout = false});

  /// Puts the cursor in About on arrival, for a card's edit pencil.
  final bool focusAbout;

  @override
  ConsumerState<ProfileFieldsSection> createState() =>
      _ProfileFieldsSectionState();
}

class _ProfileFieldsSectionState extends ConsumerState<ProfileFieldsSection> {
  final _pronouns = TextEditingController();
  final _about = TextEditingController();
  final _pronounsFocus = FocusNode();
  final _aboutFocus = FocusNode();
  late final ProviderContainer _container;
  bool _seeded = false;
  bool _leaving = false;

  @override
  void initState() {
    super.initState();
    _container = ProviderScope.containerOf(context, listen: false);
    _pronounsFocus.addListener(() => _onBlur(_pronounsFocus, _savePronouns));
    _aboutFocus.addListener(() => _onBlur(_aboutFocus, _saveAbout));
  }

  @override
  void dispose() {
    // Disposing a focused node never notifies it, so an edit still in a focused field would be lost.
    if (_seeded) {
      _leaving = true;
      unawaited(_savePronouns());
      unawaited(_saveAbout());
    }
    _pronounsFocus.dispose();
    _aboutFocus.dispose();
    _pronouns.dispose();
    _about.dispose();
    super.dispose();
  }

  /// What the server last accepted, so a blur with nothing changed sends nothing.
  String? _savedPronouns;
  String? _savedAbout;

  /// Why the last save of each field was refused, shown under it until the
  /// text changes; a refusal used to vanish and leave the text silently unsaved.
  String? _pronounsError;
  String? _aboutError;

  void _seed(api.Me me) {
    if (_seeded) return;
    _seeded = true;
    _pronouns.text = _savedPronouns = me.pronouns ?? '';
    _about.text = _savedAbout = me.about ?? '';
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.invalidate(profileDraftProvider);
      if (widget.focusAbout) _aboutFocus.requestFocus();
    });
  }

  /// Takes up what another device or a copy from another Space wrote, unless somebody is typing here.
  void _follow(api.Me me) {
    if (!_seeded) return;
    final pronouns = me.pronouns ?? '';
    final about = me.about ?? '';
    if (_pronouns.text == _savedPronouns && !_pronounsFocus.hasFocus) {
      _pronouns.text = _savedPronouns = pronouns;
    }
    if (_about.text == _savedAbout && !_aboutFocus.hasFocus) {
      _about.text = _savedAbout = about;
    }
    _publishDraft();
  }

  void _onBlur(FocusNode node, Future<void> Function() save) {
    if (node.hasFocus) return;
    unawaited(save());
  }

  Future<void> _savePronouns() async {
    final text = _pronouns.text.trim();
    if (text == _savedPronouns) return;
    if (hidesTextOutsideEmoji(text)) {
      if (!_leaving) setState(() => _pronounsError = hiddenCharactersRefusal);
      return;
    }
    final container = _container;
    try {
      await container.read(memberActionsProvider).updateMe(pronouns: text);
      _savedPronouns = text;
      container.invalidate(meProvider);
    } on api.ApiException catch (e, stack) {
      final sentence = reportFailureSentence(
        api.LogTag.ui,
        'save the pronouns',
        e,
        stack,
      );
      if (mounted) setState(() => _pronounsError = sentence);
    }
  }

  Future<void> _saveAbout() async {
    final text = _about.text.trim();
    if (text == _savedAbout) return;
    if (hidesTextOutsideEmoji(text.replaceAll('\n', ''))) {
      if (!_leaving) setState(() => _aboutError = hiddenCharactersRefusal);
      return;
    }
    final container = _container;
    try {
      await container.read(memberActionsProvider).updateMe(about: text);
      _savedAbout = text;
      container.invalidate(meProvider);
    } on api.ApiException catch (e, stack) {
      final sentence = reportFailureSentence(
        api.LogTag.ui,
        'save the about text',
        e,
        stack,
      );
      if (mounted) setState(() => _aboutError = sentence);
    }
  }

  void _publishDraft() {
    ref.read(profileDraftProvider.notifier).state = (
      pronouns: _pronouns.text,
      about: _about.text,
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    ref.listen(meProvider, (_, next) {
      if (next.valueOrNull case final me? when !next.isLoading) _follow(me);
    });
    final me = ref.watch(meProvider).valueOrNull;
    if (me != null) _seed(me);

    final pronounsField = _Labelled(
      label: 'Pronouns',
      child: AppInput(
        maxLength: api.InputLimits.pronouns,
        controller: _pronouns,
        focusNode: _pronounsFocus,
        enabled: _seeded,
        placeholder: 'e.g. she/her',
        semanticLabel: 'Pronouns',
        errorText: _pronounsError,
        onChanged: (_) {
          if (_pronounsError != null) setState(() => _pronounsError = null);
          _publishDraft();
        },
        onSubmitted: (_) => _pronounsFocus.unfocus(),
      ),
    );
    return SettingsSectionCard(
      title: 'About you',
      topGap: kDenseSectionTopGap,
      children: [
        SettingsCardBlock(
          gap: 12,
          children: [
            pronounsField,
            _Labelled(
              label: 'About',
              trailing: ValueListenableBuilder(
                valueListenable: _about,
                builder: (context, value, _) => Text(
                  '${inputCharCount(value.text)} / ${api.InputLimits.about}',
                  style: AppText.code.copyWith(
                    fontSize: AppText.micro.fontSize,
                    color: tokens.textSecondary,
                  ),
                ),
              ),
              child: AppInput(
                maxLength: api.InputLimits.about,
                counterNearLimit: false,
                minLines: 3,
                maxLines: 3,
                controller: _about,
                focusNode: _aboutFocus,
                enabled: _seeded,
                placeholder: 'Maintainer. If the build breaks, I broke it.',
                semanticLabel: 'About',
                errorText: _aboutError,
                onChanged: (_) {
                  if (_aboutError != null) setState(() => _aboutError = null);
                  _publishDraft();
                },
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _Labelled extends StatelessWidget {
  const _Labelled({required this.label, required this.child, this.trailing});

  final String label;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final style = AppText.caption.copyWith(
      color: tokens.textPrimary,
      fontWeight: AppWeights.medium,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        Row(
          children: [
            Expanded(child: Text(label, style: style)),
            ?trailing,
          ],
        ),
        child,
      ],
    );
  }
}
