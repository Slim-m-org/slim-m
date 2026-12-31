// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a ready-made bot cannot start without, one control each.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/labeled_field.dart';
import '../../channels/providers/channel_permissions.dart';
import '../../channels/widgets/channel_kind_icon.dart';
import '../providers/ready_bots.dart';
import 'settings_hairline.dart';
import 'settings_select_row.dart';

class ReadyBotFields extends ConsumerWidget {
  const ReadyBotFields({
    super.key,
    required this.bot,
    required this.values,
    required this.onChanged,
    this.showMissing = false,
    this.isRuled = true,
  });

  final ReadyBot bot;

  /// By [ReadyBotSetting.name].
  final Map<String, String> values;

  /// Hears one setting at a time, so a list left open cannot undo what was typed meanwhile.
  final void Function(String name, String value) onChanged;

  /// Marks what is still empty, once somebody tried to go on without it.
  final bool showMissing;

  /// Lines between the controls, as a card has them and a sheet has not.
  final bool isRuled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controls = [
      for (final setting in bot.settings)
        KeyedSubtree(
          key: ValueKey('${bot.id} ${setting.name}'),
          child: setting.channel
              ? _channel(context, ref, setting)
              : _text(setting),
        ),
    ];
    if (isRuled) return SettingsRowGroup(children: controls);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: controls,
    );
  }

  String? _error(ReadyBotSetting setting) {
    final value = values[setting.name] ?? '';
    final isUnfinished = value.isEmpty || setting.isBeginning(value);
    return isUnfinished && !showMissing ? null : setting.problemWith(value);
  }

  Widget _channel(
    BuildContext context,
    WidgetRef ref,
    ReadyBotSetting setting,
  ) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final channels =
        ref.watch(myVisibleChannelsProvider).valueOrNull ?? const [];
    final choices = [
      for (final c in channels)
        if (const {'text', 'voice', 'canvas'}.contains(c.kind))
          SettingsChoice(
            value: c.id,
            label: c.name,
            leading: ChannelKindIcon(
              glyph: ChannelGlyphKind.of(c.kind),
              restricted: c.restricted ?? false,
              color: tokens.textSecondary,
            ),
          ),
    ];
    return SettingsSelectRow<String>(
      label: setting.label,
      value: values[setting.name],
      unknownLabel: 'Choose',
      enabled: choices.isNotEmpty,
      choices: choices,
      onChanged: (id) => onChanged(setting.name, id),
      errorText: _error(setting),
    );
  }

  Widget _text(ReadyBotSetting setting) => Padding(
    padding: EdgeInsets.symmetric(
      horizontal: AppSpacing.s16,
      vertical: isRuled ? AppSpacing.s16 : AppSpacing.s8,
    ),
    child: LabeledField(
      label: setting.label,
      child: AppInput(
        semanticLabel: setting.label,
        placeholder: switch (setting.example) {
          final example? => 'e.g. $example',
          null => null,
        },
        obscureText: setting.secret,
        autocorrect: false,
        errorText: _error(setting),
        onChanged: (value) => onChanged(setting.name, value.trim()),
      ),
    ),
  );
}
