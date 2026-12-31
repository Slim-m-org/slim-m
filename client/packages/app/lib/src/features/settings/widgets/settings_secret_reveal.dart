// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The card that shows a secret exactly once (a bot token, a webhook URL).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import 'settings_section_header.dart';

/// One value to copy, drawn on one line.
class SecretField {
  const SecretField({
    required this.label,
    required this.value,
    required this.copyLabel,
    this.summary,
  });

  final String label;
  final String value;

  /// Names the copy button, which is only an icon.
  final String copyLabel;

  /// Drawn in place of [value], where that is several lines or repeats another field.
  final String? summary;
}

/// A whole file to copy or save, as the main thing on the card.
class SecretFile {
  const SecretFile({
    required this.text,
    required this.copyLabel,
    required this.onSave,
    required this.steps,
    this.isComplete = true,
  });

  final String text;
  final String copyLabel;

  /// False when the person dismissed the save step.
  final Future<bool> Function() onSave;

  /// What to do with it, one line each; a part between backticks is drawn as code.
  final List<String> steps;

  /// False while the card still asks for something that belongs in it.
  final bool isComplete;
}

/// [fields] stay on screen until [onDismiss]; the server keeps only a hash.
class SettingsSecretReveal extends StatefulWidget {
  const SettingsSecretReveal({
    super.key,
    required this.title,
    required this.fields,
    required this.onDismiss,
    this.file,
    this.rows = const [],
    this.waiting,
  });

  final String title;
  final List<SecretField> fields;
  final SecretFile? file;

  /// Rows that lead to [file], which then follows them in place of leading the card.
  final List<Widget> rows;

  /// What cannot be done before [onDismiss], beside the button for it.
  final String? waiting;
  final VoidCallback onDismiss;

  @override
  State<SettingsSecretReveal> createState() => _SettingsSecretRevealState();
}

class _SettingsSecretRevealState extends State<SettingsSecretReveal> {
  static const _confirmationHold = Duration(seconds: 2);
  static const _saved = 'Saved';
  String? _done;
  String? _refused;
  bool _saveFailed = false;
  Timer? _reset;

  @override
  void initState() {
    super.initState();
    // It stands above a list, whose lower rows can ask for it from out of sight.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || Scrollable.maybeOf(context) == null) return;
      unawaited(
        Scrollable.ensureVisible(
          context,
          duration: AppMotion.reduced(context, AppMotion.base),
        ),
      );
    });
  }

  @override
  void dispose() {
    _reset?.cancel();
    super.dispose();
  }

  /// [what] names the button that says so for a moment.
  void _confirm(String what) {
    if (!mounted) return;
    setState(() {
      _done = what;
      _refused = null;
      _saveFailed = false;
    });
    _reset?.cancel();
    _reset = Timer(_confirmationHold, () {
      if (mounted) setState(() => _done = null);
    });
  }

  Future<void> _copy(String copyLabel, String value) async {
    try {
      await Clipboard.setData(ClipboardData(text: value));
    } on Object catch (error, stack) {
      api.reportFailure(api.LogTag.ui, 'copy a one-time secret', error, stack);
      if (mounted) setState(() => _refused = value);
      return;
    }
    _confirm(copyLabel);
  }

  Future<void> _save(SecretFile file) async {
    try {
      if (await file.onSave()) _confirm(_saved);
    } on Object catch (error, stack) {
      api.reportFailure(api.LogTag.ui, 'save a one-time secret', error, stack);
      if (mounted) setState(() => _saveFailed = true);
    }
  }

  Widget _heading(AppTokens tokens) => Row(
    spacing: AppSpacing.s12,
    children: [
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.ui.copyWith(
                color: tokens.textPrimary,
                fontWeight: AppWeights.semi,
              ),
            ),
            Text(
              'Shown only once.',
              style: AppText.caption.copyWith(color: tokens.warnText),
            ),
            if (widget.waiting case final waiting?)
              Text(
                waiting,
                style: AppText.caption.copyWith(color: tokens.textSecondary),
              ),
          ],
        ),
      ),
      AppButton(
        label: 'Done',
        variant: AppButtonVariant.secondary,
        size: AppButtonSize.sm,
        onPressed: widget.onDismiss,
      ),
    ],
  );

  TableRow _row(AppTokens tokens, SecretField field) => TableRow(
    children: [
      Padding(
        padding: const EdgeInsets.only(right: AppSpacing.s12),
        child: Text(
          field.label,
          style: AppText.label.copyWith(color: tokens.textSecondary),
        ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.s4),
        child: _ValueBox(
          field: field,
          isCopied: _done == field.copyLabel,
          onCopy: () => _copy(field.copyLabel, field.value),
        ),
      ),
    ],
  );

  List<Widget> _file(AppTokens tokens, SecretFile file) => [
    Wrap(
      spacing: AppSpacing.s8,
      runSpacing: AppSpacing.s8,
      children: [
        AppButton(
          label: _done == file.copyLabel ? 'Copied' : file.copyLabel,
          icon: _done == file.copyLabel ? AppIcons.check : AppIcons.copy,
          variant: AppButtonVariant.primary,
          disabled: !file.isComplete,
          onPressed: () => _copy(file.copyLabel, file.text),
        ),
        AppButton(
          label: _done == _saved ? _saved : 'Save',
          icon: _done == _saved ? AppIcons.check : AppIcons.download,
          disabled: !file.isComplete,
          onPressed: () => _save(file),
        ),
      ],
    ),
    if (_saveFailed)
      const AppErrorState(message: 'Could not save. Copy it instead.'),
    Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: AppSpacing.s4,
      children: [
        for (final (index, step) in file.steps.indexed)
          _Step(number: index + 1, text: step),
      ],
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final file = switch (widget.file) {
      final file? => _file(tokens, file),
      null => const <Widget>[],
    };
    return SettingsSectionCard(
      topGap: kSettingsFirstCardGap,
      children: [
        SettingsCardBlock(
          gap: file.isEmpty ? AppSpacing.s8 : AppSpacing.s12,
          children: [
            _heading(tokens),
            if (widget.rows.isEmpty) ...file,
            Table(
              columnWidths: const {0: IntrinsicColumnWidth()},
              defaultVerticalAlignment: TableCellVerticalAlignment.middle,
              children: [for (final f in widget.fields) _row(tokens, f)],
            ),
            if (_refused case final value?) ...[
              const AppErrorState(
                message: 'Could not copy. Select the text below instead.',
              ),
              SelectableText(value, style: AppText.code),
            ],
          ],
        ),
        ...widget.rows,
        if (widget.rows.isNotEmpty && file.isNotEmpty)
          SettingsCardBlock(gap: AppSpacing.s12, children: file),
      ],
    );
  }
}

/// One numbered line of [SecretFile.steps].
class _Step extends StatelessWidget {
  const _Step({required this.number, required this.text});

  final int number;
  final String text;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final style = AppText.ui.copyWith(color: tokens.textPrimary);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      spacing: AppSpacing.s8,
      children: [
        Text('$number.', style: style.copyWith(color: tokens.textSecondary)),
        Expanded(
          child: Text.rich(
            TextSpan(
              children: [
                for (final (index, part) in text.split('`').indexed)
                  TextSpan(
                    text: part,
                    style: index.isOdd
                        ? AppText.code.copyWith(color: tokens.textPrimary)
                        : style,
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _ValueBox extends StatelessWidget {
  const _ValueBox({
    required this.field,
    required this.isCopied,
    required this.onCopy,
  });

  final SecretField field;
  final bool isCopied;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.surfaceSunken,
        borderRadius: BorderRadius.circular(AppRadii.control),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Padding(
        padding: const EdgeInsets.only(
          left: AppSpacing.s12,
          right: AppSpacing.s4,
          top: AppSpacing.s4,
          bottom: AppSpacing.s4,
        ),
        child: Row(
          spacing: AppSpacing.s8,
          children: [
            Expanded(
              // The label and the button say what this is; nobody wants a token read aloud.
              child: ExcludeSemantics(
                child: Text(
                  field.summary ?? field.value,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.code.copyWith(color: tokens.textPrimary),
                ),
              ),
            ),
            AppIconButton(
              icon: isCopied ? AppIcons.check : AppIcons.copy,
              size: AppIconButtonSize.sm,
              iconSize: AppSizes.icon16,
              semanticLabel: isCopied ? 'Copied' : field.copyLabel,
              tooltip: isCopied ? 'Copied' : field.copyLabel,
              onPressed: onCopy,
            ),
          ],
        ),
      ),
    );
  }
}
