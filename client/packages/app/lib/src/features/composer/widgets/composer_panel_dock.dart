// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The slot under the phone composer where a panel takes the keyboard's place.
///
/// The panel is laid out at the keyboard's last height and revealed by however
/// much of that space the keyboard has not yet filled, so the composer stays
/// put while the keyboard drops away or comes back. At `kCompactWidth` and
/// above this draws nothing; width decides, never platform.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../providers/composer_panel.dart';
import 'composer_inline_picker.dart';
import 'composer_panel_frame.dart' show composerPanelGap;
import 'composer_photo_strip.dart';
import 'staged_attachment_model.dart';

/// How long a leaving panel waits for a keyboard that may never come, such as a hardware one.
const composerPanelKeyboardWait = Duration(milliseconds: 450);

/// How long the keyboard must hold still before its height counts as settled.
const composerKeyboardSettle = Duration(milliseconds: 120);

/// The panel's height while its own search field has the keyboard, so results stay visible above it.
const double _searchingHeight = 280;

class ComposerPanelDock extends ConsumerStatefulWidget {
  const ComposerPanelDock({
    super.key,
    required this.channelId,
    required this.stageFile,
    required this.onBrowse,
    required this.showGifTab,
    required this.onSelectEmoji,
    required this.onPickedGif,
  });

  final String channelId;
  final Future<void> Function(FileSource file) stageFile;
  final VoidCallback onBrowse;
  final bool showGifTab;
  final ValueChanged<String> onSelectEmoji;
  final ValueChanged<api.Attachment> onPickedGif;

  @override
  ConsumerState<ComposerPanelDock> createState() => _ComposerPanelDockState();
}

class _ComposerPanelDockState extends ConsumerState<ComposerPanelDock>
    with WidgetsBindingObserver {
  Timer? _giveUp;
  Timer? _settled;
  late ProviderContainer _container;
  double _keyboard = 0;

  /// Tells whether the panel's own search field has focus; takes none itself.
  final _inside = FocusNode(
    debugLabel: 'composer panel',
    canRequestFocus: false,
    skipTraversal: true,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _container = ProviderScope.containerOf(context, listen: false);
  }

  @override
  void didUpdateWidget(ComposerPanelDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.channelId != widget.channelId) {
      _clear(oldWidget.channelId);
    }
  }

  /// The panel belongs to a mounted composer; whatever is left would hold the shell's inset and come back unasked.
  void _clear(String channelId) {
    final container = _container;
    Future.microtask(() {
      // A container torn down with the app has nothing left to clear.
      try {
        container.read(composerPanelProvider(channelId).notifier).state = null;
        container.read(composerPanelLeavingProvider(channelId).notifier).state =
            null;
      } on StateError {
        return;
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _keyboard = _readKeyboard();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _giveUp?.cancel();
    _settled?.cancel();
    _clear(widget.channelId);
    _inside.dispose();
    super.dispose();
  }

  double _readKeyboard() {
    final view = View.of(context);
    return view.viewInsets.bottom / view.devicePixelRatio;
  }

  @override
  void didChangeMetrics() {
    final now = _readKeyboard();
    // Only a rising keyboard that then holds still says how tall it is; a falling one is on its way out.
    if (now != _keyboard) {
      _settled?.cancel();
      if (now > _keyboard) {
        _settled = Timer(composerKeyboardSettle, _recordKeyboard);
      }
    }
    final showing =
        ref.read(composerPanelProvider(widget.channelId)) != null ||
        ref.read(composerPanelLeavingProvider(widget.channelId)) != null;
    if (showing) {
      setState(() => _keyboard = now);
    } else {
      _keyboard = now;
    }
    if (now >= _target(context)) _finishLeaving();
  }

  void _recordKeyboard() {
    if (_keyboard > 0) {
      ref.read(lastKeyboardHeightProvider.notifier).state = _keyboard;
    }
  }

  double _target(BuildContext context) {
    final known = ref.read(lastKeyboardHeightProvider);
    if (known > 0) return known;
    final size = MediaQuery.sizeOf(context);
    return fallbackPanelHeight(
      size.height,
      MediaQuery.viewPaddingOf(context).bottom,
    );
  }

  void _finishLeaving() {
    _giveUp?.cancel();
    final leaving = composerPanelLeavingProvider(widget.channelId);
    if (ref.read(leaving) != null) {
      ref.read(leaving.notifier).state = null;
    }
  }

  void _close() => closeComposerPanel(ref, widget.channelId);

  Widget _panel(ComposerPanelRequest shown, double height) =>
      switch (shown.panel) {
        ComposerPanel.photos => ComposerPhotoStrip(
          height: height,
          onAttach: widget.stageFile,
          onBrowse: widget.onBrowse,
          onClose: _close,
        ),
        ComposerPanel.emoji || ComposerPanel.gif => ComposerInlinePicker(
          key: ValueKey(shown),
          request: shown,
          height: height,
          showGifTab: widget.showGifTab,
          channelId: widget.channelId,
          onSelectEmoji: widget.onSelectEmoji,
          onPickedGif: widget.onPickedGif,
          onClose: _close,
        ),
      };

  /// A sheet or dialog on the root navigator, or a route over this page, is the one back should close.
  bool _covered() =>
      ModalRoute.of(context)?.isCurrent != true ||
      Navigator.of(context, rootNavigator: true).canPop();

  /// The system back gesture closes the panel before it leaves the screen; a tree with no router has none to hand.
  Widget _closeOnBack({required bool enabled, required Widget child}) {
    if (Router.maybeOf(context) == null) return child;
    return BackButtonListener(
      onBackButtonPressed: () async {
        if (!enabled || _covered()) return false;
        _close();
        return true;
      },
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final id = widget.channelId;
    ref.listen(composerPanelLeavingProvider(id), (_, leaving) {
      _giveUp?.cancel();
      if (leaving != null) {
        _giveUp = Timer(composerPanelKeyboardWait, _finishLeaving);
      }
    });
    final open = ref.watch(composerPanelProvider(id));
    final shown = open ?? ref.watch(composerPanelLeavingProvider(id));
    if (shown == null || MediaQuery.sizeOf(context).width >= kCompactWidth) {
      return const SizedBox.shrink();
    }
    ref.watch(lastKeyboardHeightProvider);
    final target = _target(context);
    final searching = _inside.hasFocus && _keyboard > 0;
    final laidOut = searching ? math.min(target, _searchingHeight) : target;
    final revealed = searching ? laidOut : math.max(0.0, target - _keyboard);
    return _closeOnBack(
      enabled: open != null,
      child: Focus(
        focusNode: _inside,
        includeSemantics: false,
        onFocusChange: (_) => setState(() {}),
        child: SizedBox(
          height: composerPanelGap + revealed,
          child: ClipRect(
            child: OverflowBox(
              alignment: Alignment.topCenter,
              minHeight: composerPanelGap + laidOut,
              maxHeight: composerPanelGap + laidOut,
              child: Padding(
                padding: const EdgeInsets.only(top: composerPanelGap),
                child: _panel(shown, laidOut),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
