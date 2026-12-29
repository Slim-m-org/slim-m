// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The rules new members accept before they can take part.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../channels/providers/channel_permissions.dart';
import '../providers/join_gate_providers.dart';
import '../../../widgets/run_guarded.dart';
import 'settings_draft_guard.dart';
import 'settings_field.dart';
import 'settings_section_header.dart';
import 'settings_select_row.dart';
import 'settings_toggle_row.dart';
import '../providers/settings_actions.dart';
import '../../../widgets/load_error_block.dart';

/// The rules channel choice for "none".
const _noChannel = '';

class JoinGateSection extends ConsumerWidget {
  const JoinGateSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final gate = ref.watch(joinGateProvider);
    return gate.when(
      skipError: true,
      loading: () => const SizedBox.shrink(),
      error: (e, _) => SettingsSectionCard(
        title: 'Rules',
        children: [
          LoadErrorBlock(
            message: 'Could not load the rules.',
            onRetry: () => ref.invalidate(joinGateProvider),
          ),
        ],
      ),
      data: (loaded) => _JoinGateForm(initial: loaded),
    );
  }
}

class _JoinGateForm extends ConsumerStatefulWidget {
  const _JoinGateForm({required this.initial});

  final api.JoinGate initial;

  @override
  ConsumerState<_JoinGateForm> createState() => _JoinGateFormState();
}

class _JoinGateFormState extends ConsumerState<_JoinGateForm>
    with GuardedActionState<_JoinGateForm> {
  late bool _enabled = widget.initial.enabled;
  late String _channel = widget.initial.rulesChannelId ?? _noChannel;
  late final _rules = TextEditingController(text: widget.initial.rules);
  late bool _savedEnabled = _enabled;
  late String _savedChannel = _channel;
  late String _savedRules = _rules.text.trim();
  bool _saving = false;
  String? _rulesError;

  bool get _dirty =>
      _enabled != _savedEnabled ||
      _channel != _savedChannel ||
      _rules.text.trim() != _savedRules;

  @override
  void dispose() {
    _rules.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final rules = _rules.text.trim();
    if (_enabled && rules.isEmpty) {
      setState(() => _rulesError = 'Write the rules before turning this on.');
      return;
    }
    setState(() {
      _saving = true;
      _rulesError = null;
    });
    final (enabled, channel) = (_enabled, _channel);
    final gate = api.JoinGate(
      enabled: enabled,
      rules: rules,
      rulesChannelId: channel == _noChannel ? null : channel,
      joinsPaused: widget.initial.joinsPaused,
    );
    final ok = await guard(
      whatFailed: 'save the rules',
      action: () => ref.read(settingsActionsProvider).setJoinGate(gate),
    );
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (!ok) return;
      _savedEnabled = enabled;
      _savedChannel = channel;
      _savedRules = rules;
    });
    if (ok) ref.invalidate(joinGateProvider);
  }

  @override
  Widget build(BuildContext context) {
    final channels =
        ref.watch(myVisibleChannelsProvider).valueOrNull ?? const [];
    final textChannels = channels.where((c) => c.kind == 'text');
    final choices = [
      const SettingsChoice(value: _noChannel, label: 'None'),
      for (final c in textChannels)
        SettingsChoice(value: c.id, label: '#${c.name}'),
    ];
    return DraftLeaveScope(
      dirty: _dirty,
      saving: _saving,
      child: _card(choices),
    );
  }

  Widget _card(List<SettingsChoice<String>> choices) {
    final error = actionError;
    return SettingsSectionCard(
      title: 'Rules',
      children: [
        SettingsToggleRow(
          label: 'Accept the rules first',
          description:
              'Until they accept the rules, they can only read the rules channel.',
          semanticLabel: 'Accept the rules first',
          value: _enabled,
          onChanged: _saving ? null : (v) => setState(() => _enabled = v),
        ),
        SettingsCardBlock(
          children: [
            SettingsField(
              label: 'Rules',
              child: AppInput(
                controller: _rules,
                placeholder: 'Be kind. No spam.',
                minLines: 4,
                maxLines: 12,
                counterMax: api.InputLimits.spaceRules,
                keyboardType: TextInputType.multiline,
                errorText: _rulesError,
                onChanged: (_) => setState(() {}),
                semanticLabel: 'Rules',
              ),
            ),
          ],
        ),
        SettingsSelectRow<String>(
          label: 'Rules channel',
          value: choices.any((c) => c.value == _channel)
              ? _channel
              : _noChannel,
          choices: choices,
          sheetTitle: 'Rules channel',
          onChanged: (v) => setState(() => _channel = v),
        ),
        SettingsCardBlock(
          children: [
            if (error != null)
              AppErrorState(message: error, onDismiss: clearActionError),
            Align(
              alignment: Alignment.centerRight,
              child: AppButton(
                label: 'Save',
                variant: AppButtonVariant.primary,
                busy: _saving,
                onPressed: _save,
              ),
            ),
          ],
        ),
      ],
    );
  }
}
