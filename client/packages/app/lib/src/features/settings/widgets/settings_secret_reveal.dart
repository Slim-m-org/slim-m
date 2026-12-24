// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The card that shows a secret exactly once (a bot token, a webhook URL).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import 'settings_section_header.dart';

/// The same secret in the shape another kind of program expects.
class SettingsSecretTwin {
  const SettingsSecretTwin({
    required this.label,
    required this.value,
    required this.valueSemanticsLabel,
    required this.copyLabel,
    this.beside,
  });

  /// Which program takes it.
  final String label;
  final String value;
  final String valueSemanticsLabel;
  final String copyLabel;

  /// Something that is no secret and goes into the same program.
  final ({String label, String value, String copyLabel})? beside;
}

/// [value] stays on screen until [onDismiss]; the server keeps only a hash.
class SettingsSecretReveal extends StatefulWidget {
  const SettingsSecretReveal({
    super.key,
    required this.warning,
    required this.value,
    required this.valueSemanticsLabel,
    required this.copyLabel,
    required this.onDismiss,
    this.extraCopyLabel,
    this.extraCopyValue,
    this.label,
    this.twin,
  });

  final String warning;
  final String value;
  final String valueSemanticsLabel;
  final String copyLabel;
  final VoidCallback onDismiss;

  /// A second copy action for the same secret in another shape, never drawn.
  final String? extraCopyLabel;
  final String? extraCopyValue;

  /// Which program takes [value], said where there is a [twin].
  final String? label;
  final SettingsSecretTwin? twin;

  @override
  State<SettingsSecretReveal> createState() => _SettingsSecretRevealState();
}

class _SettingsSecretRevealState extends State<SettingsSecretReveal> {
  static const _confirmationHold = Duration(seconds: 2);
  String? _copiedLabel;
  bool _copyFailed = false;
  Timer? _reset;

  @override
  void dispose() {
    _reset?.cancel();
    super.dispose();
  }

  Future<void> _copy(String label, String text) async {
    try {
      await Clipboard.setData(ClipboardData(text: text));
    } on Object catch (error, stack) {
      api.reportFailure(api.LogTag.ui, 'copy a one-time secret', error, stack);
      if (mounted) setState(() => _copyFailed = true);
      return;
    }
    if (!mounted) return;
    setState(() {
      _copiedLabel = label;
      _copyFailed = false;
    });
    _reset?.cancel();
    _reset = Timer(_confirmationHold, () {
      if (mounted) setState(() => _copiedLabel = null);
    });
  }

  Widget _secret(AppTokens tokens, String? label, String value, String said) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: AppSpacing.s4,
        children: [
          if (label != null)
            Text(
              label,
              style: AppText.label.copyWith(color: tokens.textSecondary),
            ),
          SelectableText(value, style: AppText.code, semanticsLabel: said),
        ],
      );

  Widget _actions(List<Widget> buttons) => Wrap(
    spacing: AppSpacing.s8,
    runSpacing: AppSpacing.s8,
    children: buttons,
  );

  Widget _copyButton(
    String label,
    String text, {
    AppButtonVariant variant = AppButtonVariant.secondary,
  }) => AppButton(
    label: _copiedLabel == label ? 'Copied' : label,
    variant: variant,
    size: AppButtonSize.sm,
    icon: AppIcons.copy,
    onPressed: () => _copy(label, text),
  );

  Widget _done() => AppButton(
    label: 'Done',
    variant: AppButtonVariant.secondary,
    size: AppButtonSize.sm,
    onPressed: widget.onDismiss,
  );

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return SettingsSectionCard(
      children: [
        SettingsCardBlock(
          gap: AppSpacing.s12,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: AppSpacing.s8,
              children: [
                Icon(AppIcons.warning, size: 18, color: tokens.warnText),
                Expanded(
                  child: Text(
                    widget.warning,
                    style: AppText.caption.copyWith(color: tokens.textPrimary),
                  ),
                ),
              ],
            ),
            _secret(
              tokens,
              widget.label,
              widget.value,
              widget.valueSemanticsLabel,
            ),
            _actions([
              _copyButton(
                widget.copyLabel,
                widget.value,
                variant: AppButtonVariant.primary,
              ),
              if (widget.extraCopyLabel case final label?)
                _copyButton(label, widget.extraCopyValue ?? widget.value),
              if (widget.twin == null) _done(),
            ]),
            if (widget.twin case final twin?) ...[
              _secret(tokens, twin.label, twin.value, twin.valueSemanticsLabel),
              if (twin.beside case final beside?)
                _secret(tokens, beside.label, beside.value, beside.value),
              _actions([
                _copyButton(twin.copyLabel, twin.value),
                if (twin.beside case final beside?)
                  _copyButton(beside.copyLabel, beside.value),
                _done(),
              ]),
            ],
            if (_copyFailed)
              const AppErrorState(
                message:
                    'Could not copy. Select the text above and copy it by hand.',
              ),
          ],
        ),
      ],
    );
  }
}
