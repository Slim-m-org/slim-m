// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One bot call control as a dock chip. A plain control is used on press; one
/// that offers options opens them as a menu, and the pick is the use.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/context_menu_region.dart';
import '../../../widgets/hover_reveal.dart';
import '../../modules/widgets/module_slot_icons.dart';
import '../providers/player_seek.dart' show seekHoldTimeout;
import 'call_dock_button.dart';

/// A control used, with the option chosen when it offers a choice.
typedef BotControlUse = void Function(api.BotUiEntry control, String? optionId);

IconData botControlIcon(String? name) =>
    moduleSlotIcon(name) ?? AppIcons.callControl;

class BotCallControlChip extends StatefulWidget {
  const BotCallControlChip({
    super.key,
    required this.control,
    required this.pending,
    required this.offline,
    required this.onUse,
    this.choice,
  });

  final api.BotUiEntry control;
  final bool pending;
  final bool offline;
  final BotControlUse onUse;

  /// What the live session says about this control's options; it replaces the registered ones.
  final api.WatchPlayerChoice? choice;

  @override
  State<BotCallControlChip> createState() => _BotCallControlChipState();
}

class _BotCallControlChipState extends State<BotCallControlChip> {
  final _menu = GlobalKey<ContextMenuRegionState>();
  Timer? _forget;

  /// The last pick made here: a check that stays for a control the session says nothing about, a spinner for one it speaks for until the session confirms or [seekHoldTimeout] passes.
  String? _picked;

  List<api.BotUiOption> get _options =>
      widget.choice?.options ?? widget.control.options;

  @override
  void didUpdateWidget(BotCallControlChip old) {
    super.didUpdateWidget(old);
    final choice = widget.choice;
    if (choice != null && choice.selectedId == _picked) _clearPick();
  }

  void _clearPick() {
    _forget?.cancel();
    _picked = null;
  }

  @override
  void dispose() {
    _forget?.cancel();
    super.dispose();
  }

  void _pick(String id) {
    setState(() => _picked = id);
    _forget?.cancel();
    // A pick the session never confirms must not spin forever; without a session the tick stays.
    if (widget.choice != null) {
      _forget = Timer(seekHoldTimeout, () {
        if (mounted) setState(_clearPick);
      });
    }
    widget.onUse(widget.control, id);
  }

  Widget _row(api.BotUiOption option, VoidCallback close) {
    final choice = widget.choice;
    final waiting = choice != null && option.id == _picked;
    return AppMenuItem(
      label: option.label,
      selected: choice == null
          ? option.id == _picked
          : option.id == choice.selectedId && !waiting,
      trailing: waiting ? const AppSpinner(size: AppSpinnerSize.xs) : null,
      onTap: () {
        close();
        _pick(option.id);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final control = widget.control;
    final reveal = HoverRevealScope.maybeOf(context);
    final chip = CallDockButton(
      icon: botControlIcon(control.icon),
      tooltip: widget.offline
          ? '${control.label} - bot offline'
          : control.label,
      active: false,
      pending: widget.pending,
      unavailable: widget.offline,
      onPressed: _options.isEmpty
          ? () => widget.onUse(control, null)
          : () => _menu.currentState?.open(),
    );
    // An offline bot would answer 409, so it gets no menu to pick from.
    if (_options.isEmpty || widget.offline) return chip;
    return ContextMenuRegion(
      key: _menu,
      // The chip is already a tab stop and owns its press.
      ownsFocusNode: false,
      enableLongPress: false,
      opensAbove: true,
      // A fullscreen dock folds away under an open menu unless told to stay.
      onOpenChanged: (open) => reveal?.pin(open),
      itemsBuilder: (context, close) => [
        AppMenuLabel(control.label),
        for (final option in _options) _row(option, close),
      ],
      child: chip,
    );
  }
}
