// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which Space a profile comes from, with a look at it: one component for
/// joining a Space and for Settings > Profile (decision 0174).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/flush_quiet_button.dart';
import '../../../providers/effective_me.dart';
import '../../../providers/server_info.dart';
import '../../accounts/widgets/from_container.dart';
import '../../settings/widgets/settings_select_row.dart';
import '../providers/avatar_subject.dart';
import '../providers/profile_copy_controller.dart';
import 'profile_copy_preview.dart';
import 'user_avatar.dart';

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
    builder: (context, info) => builder(context, _nameOf(source)),
  );
}

String _nameOf(ProfileSource source) =>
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
                      SettingsChoice(value: source, label: _nameOf(source)),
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

/// Past this many Spaces one row with a picker stands for them all.
const _mostRows = 3;

/// The step while making an account: who to join as.
class JoinProfileChoice extends ConsumerStatefulWidget {
  const JoinProfileChoice({
    super.key,
    required this.selected,
    required this.onChanged,
  });

  /// Null is "Somebody new".
  final ProfileSource? selected;
  final ValueChanged<ProfileSource?> onChanged;

  @override
  ConsumerState<JoinProfileChoice> createState() => _JoinProfileChoiceState();
}

class _JoinProfileChoiceState extends ConsumerState<JoinProfileChoice> {
  bool _preview = false;

  @override
  Widget build(BuildContext context) {
    final sources = ref.watch(profileSourcesProvider);
    if (sources.isEmpty) return const SizedBox.shrink();
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final from = widget.selected;
    final each = sources.length <= _mostRows;
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: AppSpacing.s8,
        children: [
          Text(
            'Join as',
            style: AppText.caption.copyWith(
              color: tokens.textPrimary,
              fontWeight: AppWeights.medium,
            ),
          ),
          if (each)
            for (final source in sources)
              _SourceChoice(
                source: source,
                chosen: from == source,
                onTap: () => widget.onChanged(source),
              )
          else
            _Choice(
              label: 'Use your profile from another Space',
              chosen: from != null,
              onTap: () => widget.onChanged(from ?? sources.first),
            ),
          _Choice(
            label: 'Somebody new',
            leading: each
                ? const SizedBox.square(
                    dimension: AppAvatarSize.s32,
                    child: Icon(AppIcons.add, size: AppSizes.icon16),
                  )
                : null,
            chosen: from == null,
            onTap: () => widget.onChanged(null),
          ),
          if (each && from != null)
            Align(
              alignment: Alignment.centerLeft,
              child: FlushQuietButton(
                label: _preview ? 'Hide' : 'See what is copied',
                onPressed: () => setState(() => _preview = !_preview),
              ),
            ),
          AppRevealBand(
            child: from == null || (each && !_preview)
                ? null
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: AppSpacing.s8,
                    children: [
                      ProfileSourcePicker(
                        sources: each ? [from] : sources,
                        selected: from,
                        onChanged: widget.onChanged,
                      ),
                      Text(
                        'Copied once. This Space is not told where it came from.',
                        style: AppText.caption.copyWith(
                          color: tokens.textSecondary,
                        ),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

/// One other Space, as the person it knows them as.
class _SourceChoice extends StatelessWidget {
  const _SourceChoice({
    required this.source,
    required this.chosen,
    required this.onTap,
  });

  final ProfileSource source;
  final bool chosen;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => FromContainer(
    container: source.container,
    provider: effectiveMeProvider,
    builder: (context, me) => ProfileSourceName(
      source: source,
      builder: (context, space) => _Choice(
        label: me?.displayName ?? 'Your profile from $space',
        subtitle: me == null ? null : 'Your profile from $space',
        leading: me == null
            ? null
            : UncontrolledProviderScope(
                container: source.container,
                child: UserAvatar.known(
                  name: me.displayName,
                  userId: me.id,
                  avatarUpdatedAt: me.avatarUpdatedAt,
                  subject: AvatarSubject.person,
                  size: AppAvatarSize.s32,
                ),
              ),
        chosen: chosen,
        onTap: onTap,
      ),
    ),
  );
}

class _Choice extends StatelessWidget {
  const _Choice({
    required this.label,
    required this.chosen,
    required this.onTap,
    this.subtitle,
    this.leading,
  });

  final String label;
  final String? subtitle;
  final Widget? leading;
  final bool chosen;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border.all(color: chosen ? tokens.accent : tokens.borderSubtle),
        borderRadius: BorderRadius.circular(AppRadii.control),
      ),
      child: AppListRow(
        label: label,
        subtitle: subtitle,
        leading: leading,
        wraps: subtitle == null && leading == null,
        selected: chosen,
        stateDescription: chosen ? 'Selected' : null,
        trailing: chosen
            ? Icon(AppIcons.check, size: AppSizes.icon16, color: tokens.accent)
            : null,
        onTap: () {
          AppHaptics.selection();
          onTap();
        },
      ),
    );
  }
}
