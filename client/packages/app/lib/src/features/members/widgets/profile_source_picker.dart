// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which Space a profile comes from, with a look at it: one component for
/// joining a Space and for Settings > Profile (decision 0174).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/server_info.dart';
import '../../accounts/widgets/from_container.dart';
import '../../settings/widgets/settings_select_row.dart';
import '../providers/profile_copy_controller.dart';
import 'profile_copy_preview.dart';

/// Builds with what [source]'s Space calls itself, as its own container knows it.
class ProfileSourceName extends StatelessWidget {
  const ProfileSourceName({
    super.key,
    required this.source,
    required this.builder,
  });

  final ProfileSource source;
  final Widget Function(BuildContext context, String name) builder;

  @override
  Widget build(BuildContext context) => FromContainer(
    container: source.container,
    provider: serverInfoProvider,
    builder: (context, info) => builder(context, profileSourceName(source)),
  );
}

/// [source]'s Space by name, or its host until the Space has said.
String profileSourceName(ProfileSource source) =>
    source.container.read(serverInfoProvider).valueOrNull?.displayName ??
    Uri.parse(source.origin).host;

/// The chosen Space, a way to another one where there are several, and its profile.
class ProfileSourcePicker extends ConsumerWidget {
  const ProfileSourcePicker({
    super.key,
    required this.sources,
    required this.selected,
    required this.onChanged,
  });

  final List<ProfileSource> sources;
  final ProfileSource selected;
  final ValueChanged<ProfileSource> onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final profile = ref.watch(sourceProfileProvider(selected));
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.surfaceRaised,
        border: Border.all(color: tokens.borderSubtle),
        borderRadius: BorderRadius.circular(AppRadii.card),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadii.card - 1),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (sources.length > 1)
              ProfileSourceName(
                source: selected,
                builder: (context, _) => SettingsSelectRow<ProfileSource>(
                  label: 'From',
                  sheetTitle: 'Use your profile from',
                  value: selected,
                  choices: [
                    for (final source in sources)
                      SettingsChoice(
                        value: source,
                        label: profileSourceName(source),
                      ),
                  ],
                  onChanged: onChanged,
                ),
              ),
            profile.when(
              skipLoadingOnRefresh: false,
              data: (profile) => ProfileCopyPreview(profile: profile),
              loading: () => const Padding(
                padding: EdgeInsets.all(AppSpacing.s24),
                child: Center(child: AppSpinner(size: AppSpinnerSize.md)),
              ),
              error: (_, _) => Padding(
                padding: const EdgeInsets.all(AppSpacing.s12),
                child: AppErrorState(
                  message: 'Could not read your profile there.',
                  onRetry: () =>
                      ref.invalidate(sourceProfileProvider(selected)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
