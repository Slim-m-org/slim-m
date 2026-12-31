// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Settings > Profile's "Copy from another Space", with a look before anything
/// is replaced, and what a copy while joining left behind (decision 0174).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../api_failure.dart';
import '../../../features/settings/providers/display_preferences.dart';
import '../../composer/providers/new_account.dart';
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/profile_copy.dart';
import '../providers/profile_copy_controller.dart';
import 'profile_source_picker.dart';

class CopyProfileSection extends ConsumerStatefulWidget {
  const CopyProfileSection({super.key});

  static const title = 'Profile from another Space';

  @override
  ConsumerState<CopyProfileSection> createState() => _CopyProfileSectionState();
}

class _CopyProfileSectionState extends ConsumerState<CopyProfileSection> {
  bool _busy = false;
  String? _error;

  Future<void> _retry(ProfileSource source, Set<ProfilePart> parts) async {
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() {
      _busy = true;
      _error = null;
    });
    String? failure;
    try {
      final profile = await source.read();
      final done = await container
          .read(profileCopyProvider.notifier)
          .copy(source, profile, only: parts);
      if (!done) failure = 'This Space still refused it.';
    } on api.ApiException catch (e, stack) {
      failure = reportFailureSentence(
        api.LogTag.ui,
        'copy your profile',
        e,
        stack,
      );
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = failure;
    });
  }

  @override
  Widget build(BuildContext context) {
    final sources = ref.watch(profileSourcesProvider);
    if (sources.isEmpty) return const SizedBox.shrink();
    final left = ref.watch(profileCopyProvider);
    final from = sources.where((s) => s.origin == left?.origin).firstOrNull;
    return SettingsSectionCard(
      title: CopyProfileSection.title,
      topGap: kDenseSectionTopGap,
      children: [
        SettingsDetailRow(
          title: 'Copy from another Space',
          detail: 'Name, picture, banner, colour, pronouns and about text.',
          trailing: AppButton(
            label: 'Copy',
            size: AppButtonSize.sm,
            semanticLabel: 'Copy your profile from another Space',
            onPressed: _busy
                ? null
                : () => unawaited(showCopyProfileSheet(context)),
          ),
        ),
        if (left != null && from != null)
          ProfileSourceName(
            source: from,
            builder: (context, name) => SettingsDetailRow(
              title: 'Your ${profilePartsText(left.parts)} could not be copied',
              detail: _whyNot(left.parts) ?? 'Still there in $name.',
              error: _error,
              onErrorDismiss: () => setState(() => _error = null),
              trailing: AppButton(
                label: _busy ? 'Copying...' : 'Try again',
                size: AppButtonSize.sm,
                semanticLabel: 'Copy the rest of your profile again',
                disabled: _busy,
                onPressed: () => unawaited(_retry(from, left.parts)),
              ),
            ),
          ),
      ],
    );
  }

  /// Only a picture waits on the new account limits.
  String? _whyNot(Set<ProfilePart> parts) {
    final until = ref.watch(newAccountUntilProvider);
    if (until == null) return null;
    if (!parts.any(profilePictures.contains)) return null;
    return newAccountFileSentence(
      until,
      use24Hour: watchUse24Hour(ref, context),
    );
  }
}

/// Picks the Space, shows its profile, and copies it over the one here.
Future<void> showCopyProfileSheet(BuildContext context) => showAppSheet<void>(
  context,
  builder: (context) => const _CopyProfileSheet(),
);

class _CopyProfileSheet extends ConsumerStatefulWidget {
  const _CopyProfileSheet();

  @override
  ConsumerState<_CopyProfileSheet> createState() => _CopyProfileSheetState();
}

class _CopyProfileSheetState extends ConsumerState<_CopyProfileSheet> {
  ProfileSource? _picked;
  bool _busy = false;
  String? _error;

  Future<void> _copy(ProfileSource source, ProfileSnapshot profile) async {
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() {
      _busy = true;
      _error = null;
    });
    final copier = container.read(profileCopyProvider.notifier);
    final done = await copier.copy(source, profile);
    if (!mounted) return;
    if (done) return dismissAppSheet<void>(context);
    final left = container.read(profileCopyProvider)?.parts ?? const {};
    setState(() {
      _busy = false;
      _error = 'Your ${profilePartsText(left)} could not be copied.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final sources = ref.watch(profileSourcesProvider);
    final source = sources.contains(_picked) ? _picked : sources.firstOrNull;
    if (source == null) return const SizedBox.shrink();
    final profile = ref.watch(sourceProfileProvider(source)).valueOrNull;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.s16,
        0,
        AppSpacing.s16,
        AppSpacing.s16,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ProfileSourceName(
              source: source,
              builder: (context, name) => AppSheetHeader(
                'Copy your profile from $name?',
                caption:
                    'It replaces your profile here, once. What is empty there '
                    'stays as it is here.',
                padding: const EdgeInsets.only(bottom: AppSpacing.s12),
              ),
            ),
            ProfileSourcePicker(
              sources: sources,
              selected: source,
              onChanged: (next) => setState(() => _picked = next),
            ),
            if (_error case final error?) ...[
              const SizedBox(height: AppSpacing.s8),
              AppErrorState(
                message: error,
                onDismiss: () => setState(() => _error = null),
              ),
            ],
            const SizedBox(height: AppSpacing.s12),
            AppButton(
              label: _busy ? 'Copying...' : 'Copy',
              full: true,
              variant: AppButtonVariant.primary,
              disabled: _busy || profile == null,
              onPressed: profile == null
                  ? null
                  : () => unawaited(_copy(source, profile)),
            ),
          ],
        ),
      ),
    );
  }
}
