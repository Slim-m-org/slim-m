// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The step while making an account: which profile to start from, in one field
/// shaped like the text fields under it (decision 0175).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/effective_me.dart';
import '../../../widgets/flush_quiet_button.dart';
import '../../../widgets/labeled_field.dart';
import '../../accounts/widgets/from_container.dart';
import '../../settings/widgets/settings_select_row.dart';
import '../providers/avatar_subject.dart';
import '../providers/profile_copy_controller.dart';
import 'profile_source_picker.dart';
import 'user_avatar.dart';

/// The closed field, for a test or a tool that has to open it.
const startFromFieldKey = ValueKey('start-from');

const _label = 'Start from';
const _newProfile = 'New profile';

/// Wrapped so that "New profile" is a value a picker can return, apart from a dismissal.
typedef _Pick = ({ProfileSource? from});

class JoinProfileChoice extends ConsumerStatefulWidget {
  const JoinProfileChoice({
    super.key,
    required this.selected,
    required this.onChanged,
  });

  /// Null is "New profile".
  final ProfileSource? selected;
  final ValueChanged<ProfileSource?> onChanged;

  @override
  ConsumerState<JoinProfileChoice> createState() => _JoinProfileChoiceState();
}

class _JoinProfileChoiceState extends ConsumerState<JoinProfileChoice> {
  bool _preview = false;

  /// Keeps the field's focus while what wraps it changes with the choice.
  final _fieldState = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final sources = ref.watch(profileSourcesProvider);
    if (sources.isEmpty) return const SizedBox.shrink();
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final from = widget.selected;
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: AppSpacing.s8,
        children: [
          LabeledField(label: _label, child: _field(sources, from)),
          if (from != null)
            Align(
              alignment: Alignment.centerLeft,
              child: FlushQuietButton(
                label: _preview ? 'Hide' : 'See what is copied',
                onPressed: () => setState(() => _preview = !_preview),
              ),
            ),
          AppRevealBand(
            child: from == null || !_preview
                ? null
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: AppSpacing.s8,
                    children: [
                      ProfileSourcePicker(
                        sources: [from],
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

  Widget _field(List<ProfileSource> sources, ProfileSource? from) {
    if (from == null) {
      return _SelectField(
        key: _fieldState,
        leading: const _NewMark(size: AppAvatarSize.s20),
        name: _newProfile,
        onOpen: (anchor) => _open(anchor, sources),
      );
    }
    return FromContainer(
      container: from.container,
      provider: effectiveMeProvider,
      builder: (context, me) => ProfileSourceName(
        source: from,
        builder: (context, space) => _SelectField(
          key: _fieldState,
          leading: _Face(source: from, me: me, size: AppAvatarSize.s20),
          name: me?.displayName ?? 'Your profile from $space',
          space: me == null ? null : space,
          onOpen: (anchor) => _open(anchor, sources),
        ),
      ),
    );
  }

  Future<void> _open(BuildContext anchor, List<ProfileSource> sources) async {
    final picked = await SettingsSelectRow.pick<_Pick>(
      anchor,
      title: _label,
      value: (from: widget.selected),
      matchWidth: true,
      choices: [
        const SettingsChoice(
          value: (from: null),
          label: _newProfile,
          leading: _NewMark(size: AppAvatarSize.s32),
        ),
        for (final source in sources) _choiceFor(source),
      ],
    );
    if (picked == null || !mounted || picked.from == widget.selected) return;
    if (picked.from == null) _preview = false;
    widget.onChanged(picked.from);
  }

  SettingsChoice<_Pick> _choiceFor(ProfileSource source) {
    final me = source.container.read(effectiveMeProvider);
    final space = profileSourceName(source);
    return SettingsChoice(
      value: (from: source),
      label: me?.displayName ?? 'Your profile from $space',
      detail: me == null ? null : space,
      leading: _Face(source: source, me: me, size: AppAvatarSize.s32),
    );
  }
}

class _NewMark extends StatelessWidget {
  const _NewMark({required this.size});

  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: Icon(
      AppIcons.add,
      size: AppSizes.icon16,
      color: Theme.of(context).extension<AppTokens>()!.textSecondary,
    ),
  );
}

/// The person another Space knows, or a plain outline until the app holds them.
class _Face extends StatelessWidget {
  const _Face({required this.source, required this.me, required this.size});

  final ProfileSource source;
  final Me? me;
  final double size;

  @override
  Widget build(BuildContext context) {
    final me = this.me;
    if (me == null) {
      return SizedBox.square(
        dimension: size,
        child: Icon(
          AppIcons.account,
          size: AppSizes.icon16,
          color: Theme.of(context).extension<AppTokens>()!.textSecondary,
        ),
      );
    }
    return UncontrolledProviderScope(
      container: source.container,
      child: UserAvatar.known(
        name: me.displayName,
        userId: me.id,
        avatarUpdatedAt: me.avatarUpdatedAt,
        subject: AvatarSubject.person,
        size: size,
      ),
    );
  }
}

/// A button drawn as an [AppInput]: same floor height, outline, radius and focus ring.
class _SelectField extends StatefulWidget {
  const _SelectField({
    super.key,
    required this.leading,
    required this.name,
    required this.onOpen,
    this.space,
  });

  final Widget leading;
  final String name;
  final String? space;
  final ValueChanged<BuildContext> onOpen;

  @override
  State<_SelectField> createState() => _SelectFieldState();
}

class _SelectFieldState extends State<_SelectField> {
  bool _focused = false;

  void _open() => widget.onOpen(context);

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final space = widget.space;
    return Semantics(
      key: startFromFieldKey,
      container: true,
      button: true,
      label: _label,
      value: space == null ? widget.name : '${widget.name}, $space',
      onTap: _open,
      excludeSemantics: true,
      child: FocusableActionDetector(
        mouseCursor: SystemMouseCursors.click,
        onShowFocusHighlight: (v) => setState(() => _focused = v),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) => _open(),
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            AppHaptics.selection();
            _open();
          },
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            // Painted inside the edge, so focus never moves the layout.
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadii.control),
              border: _focused
                  ? Border.all(color: tokens.focusRing, width: 2)
                  : null,
            ),
            child: Container(
              constraints: const BoxConstraints(minHeight: _height),
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s12),
              decoration: BoxDecoration(
                color: tokens.surfaceRaised,
                borderRadius: BorderRadius.circular(AppRadii.control),
                border: Border.all(color: tokens.borderStrong),
              ),
              child: Row(
                spacing: AppSpacing.s8,
                children: [
                  widget.leading,
                  Expanded(child: _text(tokens, space)),
                  Icon(
                    AppIcons.chevronDown,
                    size: AppSizes.icon16,
                    color: tokens.textSecondary,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// [AppInput]'s middle height, which the design system does not export.
  static const double _height = 38;

  Widget _text(AppTokens tokens, String? space) => Text.rich(
    TextSpan(
      text: widget.name,
      children: [
        if (space != null)
          TextSpan(
            text: '  $space',
            style: TextStyle(color: tokens.textSecondary),
          ),
      ],
    ),
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: AppText.body.copyWith(color: tokens.textPrimary),
  );
}
