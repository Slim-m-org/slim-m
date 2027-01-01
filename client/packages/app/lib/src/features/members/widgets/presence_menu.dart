// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The caller's own status: the four choices, the call that applies one, and
/// the rail footer's avatar button that opens them as a menu or a sheet.
///
/// Lives beside the rail rather than inside `channel_rail_frame.dart` so that
/// file stays under this repo's 300-line review budget.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../providers/presence_controller.dart';
import '../providers/presence_view.dart';
import '../../../providers/kept_names.dart';
import '../../../providers/providers.dart';
import '../../../widgets/anchored_menu.dart';
import '../../../widgets/animated_menu_portal.dart';
import 'presence_indicator.dart';
import 'presence_status_field.dart';
import '../providers/status_draft.dart';
import '../../../widgets/run_guarded.dart';
import 'status_editor_sheet.dart';
import 'user_avatar.dart';
import '../providers/member_actions.dart';

/// Every visibility a caller may choose, each with the label it is offered
/// under and the state it draws as.
///
/// `hidden` is appear-offline, and it is deliberately one tap from the avatar
/// rather than buried in settings: it is the only choice here with a privacy
/// consequence, so it has to be the easiest one to reach in a hurry.
const presenceOptions = <(api.PresenceVisibility, String, AppPresence)>[
  (api.PresenceVisibility.online, 'Online', AppPresence.online),
  (api.PresenceVisibility.away, 'Away', AppPresence.away),
  (api.PresenceVisibility.dnd, 'Do not disturb', AppPresence.dnd),
  (api.PresenceVisibility.hidden, 'Appear offline', AppPresence.hidden),
];

/// Sets the caller's own visibility, and puts the echo back if the server
/// refuses it.
///
/// The local echo is set first so the menu and the footer update on the tap
/// rather than on the round trip; see [presenceVisibilityDisplayProvider] for
/// why that echo exists at all. A rejected change must not leave it asserting
/// a visibility the server never applied - a stale "appear offline" is still
/// hidden, but a stale "online" is exactly the lie this feature exists to
/// prevent.
///
/// [guard] is the caller's own [GuardedActionState.guard], so the failure
/// lands in whichever surface is already set up to render it as
/// [AppErrorState] rather than this having an opinion of its own.
Future<bool> applyPresenceVisibility(
  WidgetRef ref,
  api.PresenceVisibility visibility, {
  required Guard guard,
}) async {
  final notifier = ref.read(presenceVisibilityDisplayProvider.notifier);
  final previous = notifier.state;
  notifier.state = visibility;
  final ok = await guard(
    whatFailed: 'update your status',
    action: () =>
        ref.read(memberActionsProvider).setPresenceVisibility(visibility),
  );
  if (!ok) notifier.state = previous;
  return ok;
}

/// The status menu hung off any trigger: an anchored [AppMenu] on a pointer
/// layout, a bottom sheet under `kCompactWidth` - the same anchored-vs-sheet
/// split `member_profile.dart` uses, per `docs/design/desktop-vs-mobile.md`:
/// an anchored surface under a thumb is a review defect.
///
/// [builder] gets the callback that opens it, so the rail avatar and your own
/// profile card share one menu rather than each growing a copy.
class PresenceMenuAnchor extends StatefulWidget {
  const PresenceMenuAnchor({
    super.key,
    required this.builder,
    this.targetAnchor = Alignment.topLeft,
    this.followerAnchor = Alignment.bottomLeft,
    this.offset = const Offset(0, -4),
  });

  final Widget Function(BuildContext context, VoidCallback open) builder;
  final Alignment targetAnchor;
  final Alignment followerAnchor;
  final Offset offset;

  @override
  State<PresenceMenuAnchor> createState() => _PresenceMenuAnchorState();
}

class _PresenceMenuAnchorState extends State<PresenceMenuAnchor> {
  late final _controller = AnimatedMenuController(onHide: _dropDraft);

  // Closed by the person; a window turning narrow only takes the menu away.
  void _dropDraft() => ProviderScope.containerOf(
    context,
    listen: false,
  ).read(statusDraftProvider.notifier).state = null;

  /// A fresh [_PresenceMenuItems] owns this presentation's own guarded-action
  /// state, the same reason `member_profile.dart` gives `MemberProfileBody` a
  /// fresh instance per presentation: this content lives in the sheet route's
  /// own subtree, not the trigger's, so a refusal here cannot be shown by
  /// setting state on the trigger.
  Future<void> _openSheet(BuildContext context) async {
    final container = ProviderScope.containerOf(context, listen: false);
    var editing = false;
    await showAppSheet<void>(
      context,
      bare: true,
      builder: (sheetContext) => SafeArea(
        top: false,
        child: _PresenceMenuItems(
          onEditor: () => editing = true,
          onDone: () => dismissAppSheet<void>(sheetContext),
        ),
      ),
    );
    // The editor this leads to drops the draft itself, once it is closed.
    if (!editing) container.read(statusDraftProvider.notifier).state = null;
  }

  void _open(BuildContext context) {
    if (MediaQuery.sizeOf(context).width < kCompactWidth) {
      unawaited(_openSheet(context));
    } else {
      _controller.toggle();
    }
  }

  @override
  Widget build(BuildContext context) => AnchoredMenu(
    controller: _controller,
    targetAnchor: widget.targetAnchor,
    followerAnchor: widget.followerAnchor,
    offset: widget.offset,
    menu: _PresenceMenuItems(onDone: _controller.hide),
    child: Builder(
      builder: (context) => widget.builder(context, () => _open(context)),
    ),
  );
}

/// The rail footer's avatar, as a tap target that opens the status menu.
class PresenceMenuButton extends ConsumerStatefulWidget {
  const PresenceMenuButton({super.key});

  @override
  ConsumerState<PresenceMenuButton> createState() => _PresenceMenuButtonState();
}

class _PresenceMenuButtonState extends ConsumerState<PresenceMenuButton> {
  /// Finger-down feedback, the same shape [AppIconButton] uses: nothing else
  /// here draws a hover fill for a tap to interrupt.
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    // The kept name, so a silent server leaves the picture its initial.
    final name = ref.watch(keptOwnNameProvider) ?? '';

    return PresenceMenuAnchor(
      builder: (context, open) =>
          // A 28pt avatar is well under the touch minimum, so the tap area is
          // grown around it rather than the glyph being grown to match.
          ConstrainedBox(
            constraints: const BoxConstraints(
              minWidth: AppSizes.rowTouch,
              minHeight: AppSizes.rowTouch,
            ),
            // heightFactor: a bare Center fills any bounded height, which stretched the whole footer row and sent the menu off the top.
            child: Center(
              heightFactor: 1,
              child: FocusableTapTarget(
                semanticLabel: 'Change your status',
                // The picture tells the status there is now.
                labelSaysAll: false,
                ringRadius: AppRadii.full,
                onTap: () {
                  AppHaptics.selection();
                  open();
                },
                builder: (context, focused, hovered) => Listener(
                  onPointerDown: (_) => setState(() => _pressed = true),
                  onPointerUp: (_) => setState(() => _pressed = false),
                  onPointerCancel: (_) => setState(() => _pressed = false),
                  child: AnimatedScale(
                    scale: _pressed ? AppMotion.pressScale : 1,
                    duration: AppMotion.reduced(context, AppMotion.fast),
                    curve: AppMotion.entrance,
                    child: UserAvatar(
                      userId: ref.watch(sessionProvider).tokens?.userId,
                      name: name,
                      size: AppAvatarSize.s28,
                      presence: true,
                    ),
                  ),
                ),
              ),
            ),
          ),
    );
  }
}

/// The status choices themselves: an [AppMenu] anchored beside the avatar on
/// a pointer layout, or a bare column filling a bottom sheet on a compact
/// one - [AppSheetMenu] picks between the two off the live window width, so
/// this same widget is what both [_PresenceMenuButtonState] presentations
/// wrap.
///
/// A fresh instance per presentation, so [GuardedActionState.actionError]
/// belongs to whichever surface is open rather than to the button that
/// opened it.
class _PresenceMenuItems extends ConsumerStatefulWidget {
  const _PresenceMenuItems({required this.onDone, this.onEditor});

  /// Told ahead of [onDone] when this closes to open the status editor.
  final VoidCallback? onEditor;

  /// Closes whichever surface this is presented in: the overlay's
  /// `OverlayPortalController.hide` on a pointer layout, `Navigator.pop` in
  /// the sheet.
  final VoidCallback onDone;

  @override
  ConsumerState<_PresenceMenuItems> createState() => _PresenceMenuItemsState();
}

class _PresenceMenuItemsState extends ConsumerState<_PresenceMenuItems>
    with GuardedActionState<_PresenceMenuItems> {
  /// Applies [visibility] and closes the menu once the server has agreed to
  /// it. A refusal leaves the menu open with [actionError] rendered inline,
  /// rather than closing over a change that never happened.
  Future<void> _select(api.PresenceVisibility visibility) async {
    final ok = await applyPresenceVisibility(ref, visibility, guard: guard);
    if (ok && mounted) widget.onDone();
  }

  /// Opens the free-text status editor (backlog item 128), leaving this menu
  /// closed behind it the same way [SpaceMenuButton] hides itself before
  /// opening the create-channel sheet: this widget's own `context` still
  /// reaches the enclosing `Navigator` once closed, since closing either
  /// presentation unmounts this subtree rather than the tree above it.
  void _openStatusEditor(BuildContext context, String current) {
    widget.onEditor?.call();
    widget.onDone();
    unawaited(showStatusEditorSheet(context, current));
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final current = ref.watch(ownPresenceProvider);
    final currentStatus = ref.watch(meProvider).valueOrNull?.statusText ?? '';
    // Fixed by how it was opened, not the live width: a resize would swap the field out with its text.
    final desktop = !SheetBottomScope.of(context);

    return AppSheetMenu(
      width: 220,
      children: [
        if (desktop)
          PresenceStatusField(current: currentStatus, onDone: widget.onDone)
        else
          AppMenuItem(
            label: 'Set a status',
            leading: AppIcons.smile,
            onTap: () => _openStatusEditor(context, currentStatus),
          ),
        const AppMenuDivider(),
        const AppMenuLabel('Status'),
        for (final (visibility, label, presence) in presenceOptions)
          AppMenuItem(
            label: label,
            selected: presence == current,
            // surfaceRaised, not the default, because the dnd notch and the
            // appear-offline slash punch their mark here.
            // The row's own word says it.
            trailing: ExcludeSemantics(
              child: PresenceIndicator(
                presence: presence,
                backgroundColor: tokens.surfaceRaised,
              ),
            ),
            onTap: () => unawaited(_select(visibility)),
          ),
        if (actionError != null)
          Padding(
            padding: const EdgeInsets.all(AppSpacing.s8),
            child: AppErrorState(
              message: actionError!,
              onDismiss: clearActionError,
            ),
          ),
      ],
    );
  }
}
