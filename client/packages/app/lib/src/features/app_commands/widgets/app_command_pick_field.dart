// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A field that is filled by picking from a list which opens under it, inside
/// the form: a second surface over the form would be a modal over a modal
/// (docs/design/desktop-vs-mobile.md, rule 4).
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:slimm_api/api.dart' show foldMarks;
import 'package:slimm_design_system/design_system.dart';

import '../../palette/widgets/command_palette_rows.dart' show PaletteRowShell;

/// The rows in view at once; the half says that there are more.
const double _visibleRows = 5.5;

class AppCommandPick {
  const AppCommandPick({
    required this.value,
    required this.label,
    required this.body,
  });

  final Object value;
  final String label;

  /// The row, and what stands in the field once it is picked.
  final Widget body;
}

class AppCommandPickField extends StatefulWidget {
  const AppCommandPickField({
    super.key,
    required this.label,
    required this.text,
    required this.picks,
    required this.onText,
    required this.onPick,
    required this.onClear,
    this.chosen,
    this.placeholder,
    this.errorText,
    this.emptyMessage = 'Nothing matches.',
    this.busy = false,
    this.enabled = true,
    this.takesFirst = true,
    this.takesExact = false,
    this.autofocus = false,
    this.staysOpen = false,
    this.onOpened,
    this.onSubmitted,
  });

  /// The option's name, for a screen reader.
  final String label;
  final String text;

  /// What matches [text], best first.
  final List<AppCommandPick> picks;
  final ValueChanged<String> onText;
  final ValueChanged<AppCommandPick> onPick;
  final VoidCallback onClear;

  /// Stands in the field instead of the text once something is picked.
  final AppCommandPick? chosen;
  final String? placeholder;
  final String? errorText;
  final String emptyMessage;

  /// The picks are being fetched.
  final bool busy;
  final bool enabled;

  /// Whether Enter takes the best match of what was typed. Off where [picks]
  /// need not match it.
  final bool takesFirst;

  /// Whether leaving the field picks the one row that is called just what was typed.
  final bool takesExact;
  final bool autofocus;

  /// The field stays after a pick, to take another one.
  final bool staysOpen;
  final VoidCallback? onOpened;

  /// Enter with the list closed.
  final VoidCallback? onSubmitted;

  @override
  State<AppCommandPickField> createState() => _AppCommandPickFieldState();
}

class _AppCommandPickFieldState extends State<AppCommandPickField> {
  late final _text = TextEditingController(text: widget.text);
  late final _focus = FocusNode()..addListener(_onFocus);
  final _scroll = ScrollController();
  bool _open = false;

  /// The row the arrow keys chose; null before one was pressed.
  int? _arrowed;

  /// The row Enter takes.
  int? get _highlighted =>
      _arrowed ??
      (widget.takesFirst && widget.text.trim().isNotEmpty ? 0 : null);

  @override
  void didUpdateWidget(AppCommandPickField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text != _text.text) {
      _text.value = TextEditingValue(
        text: widget.text,
        selection: TextSelection.collapsed(offset: widget.text.length),
      );
    }
    if ((_arrowed ?? 0) >= widget.picks.length) _arrowed = null;
  }

  @override
  void dispose() {
    _focus.dispose();
    _text.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onFocus() {
    setState(() => _open = _focus.hasFocus);
    if (_focus.hasFocus) {
      widget.onOpened?.call();
    } else if (_exact case final exact? when widget.takesExact) {
      widget.onPick(exact);
    }
  }

  AppCommandPick? get _exact {
    final typed = foldMarks(widget.text.trim());
    if (typed.isEmpty) return null;
    final same = widget.picks.where((p) => foldMarks(p.label.trim()) == typed);
    return same.length == 1 ? same.single : null;
  }

  /// The focus alone does not bring back a list that was closed under it.
  void _reopen() {
    if (_focus.hasFocus && !_open) setState(() => _open = true);
  }

  double get _rowHeight =>
      AppTouchTargets.of(context) ? AppSizes.rowTouch : AppSizes.controlLg;

  void _move(int by) {
    final count = widget.picks.length;
    if (!_open) return _reopen();
    if (count == 0) return;
    final from = _highlighted ?? (by > 0 ? -1 : count);
    final to = (from + by) % count;
    setState(() => _arrowed = to);
    if (!_scroll.hasClients) return;
    final top = to * _rowHeight;
    final view = _scroll.position;
    if (top < view.pixels) {
      _scroll.jumpTo(top);
    } else if (top + _rowHeight > view.pixels + view.viewportDimension) {
      _scroll.jumpTo(top + _rowHeight - view.viewportDimension);
    }
  }

  void _pick(AppCommandPick pick) {
    setState(() => _open = widget.staysOpen);
    widget.onPick(pick);
  }

  void _onEnter() {
    final row = _highlighted;
    if (_open && row != null && widget.picks.isNotEmpty) {
      _pick(widget.picks[row]);
    } else {
      widget.onSubmitted?.call();
    }
  }

  void _clear() {
    widget.onClear();
    // The input is back in the tree only after this frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    if (widget.chosen case final chosen?) {
      return _Chosen(
        label: widget.label,
        pick: chosen,
        onClear: widget.enabled ? _clear : null,
      );
    }
    // Inside the region a press on a row does not take the focus, which would close the list under it.
    return TextFieldTapRegion(
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.arrowDown): () => _move(1),
          const SingleActivator(LogicalKeyboardKey.arrowUp): () => _move(-1),
          if (_open)
            const SingleActivator(LogicalKeyboardKey.escape): () =>
                setState(() => _open = false),
        },
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Listener(
              onPointerUp: (_) => _reopen(),
              child: AppInput(
                controller: _text,
                focusNode: _focus,
                autofocus: widget.autofocus,
                icon: Icon(
                  AppIcons.search,
                  size: AppSizes.icon16,
                  color: Theme.of(
                    context,
                  ).extension<AppTokens>()!.textSecondary,
                ),
                placeholder: widget.placeholder,
                semanticLabel: widget.label,
                errorText: _open ? null : widget.errorText,
                enabled: widget.enabled,
                trailing: widget.busy
                    ? const AppSpinner(size: AppSpinnerSize.sm)
                    : null,
                onChanged: (text) {
                  setState(() {
                    _open = true;
                    _arrowed = null;
                  });
                  widget.onText(text);
                },
                onSubmitted: (_) => _onEnter(),
              ),
            ),
            if (_open) _list(context),
          ],
        ),
      ),
    );
  }

  Widget _list(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final picks = widget.picks;
    if (picks.isEmpty && widget.busy) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s4),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border.all(color: tokens.borderSubtle),
          borderRadius: BorderRadius.circular(AppRadii.control),
        ),
        child: picks.isEmpty
            ? Padding(
                padding: const EdgeInsets.all(AppSpacing.s12),
                child: Text(
                  widget.emptyMessage,
                  style: AppText.caption.copyWith(color: tokens.textSecondary),
                ),
              )
            : SizedBox(
                height:
                    _rowHeight *
                    (picks.length > _visibleRows ? _visibleRows : picks.length),
                child: ListView.builder(
                  controller: _scroll,
                  itemExtent: _rowHeight,
                  itemCount: picks.length,
                  itemBuilder: (context, index) => PaletteRowShell(
                    highlighted: index == _highlighted,
                    touch: AppTouchTargets.of(context),
                    semanticLabel: picks[index].label,
                    onTap: () => _pick(picks[index]),
                    child: picks[index].body,
                  ),
                ),
              ),
      ),
    );
  }
}

/// What was picked, in the field's own frame, with a way to take it back.
class _Chosen extends StatelessWidget {
  const _Chosen({
    required this.label,
    required this.pick,
    required this.onClear,
  });

  final String label;
  final AppCommandPick pick;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Container(
      constraints: const BoxConstraints(minHeight: AppSizes.controlLg),
      padding: const EdgeInsets.only(
        left: AppSpacing.s12,
        right: AppSpacing.s4,
      ),
      decoration: BoxDecoration(
        color: tokens.surfaceRaised,
        border: Border.all(color: tokens.borderStrong),
        borderRadius: BorderRadius.circular(AppRadii.control),
      ),
      child: Row(
        spacing: AppSpacing.s8,
        children: [
          Expanded(
            child: Semantics(
              label: '$label: ${pick.label}',
              child: ExcludeSemantics(child: pick.body),
            ),
          ),
          AppIconButton(
            icon: AppIcons.dismiss,
            size: AppIconButtonSize.sm,
            semanticLabel: 'Clear $label',
            tooltip: 'Clear',
            onPressed: onClear,
          ),
        ],
      ),
    );
  }
}
