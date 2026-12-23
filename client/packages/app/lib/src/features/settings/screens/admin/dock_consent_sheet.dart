// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one sheet a module is installed or updated through
/// (docs/decisions/0067-module-install-consent.md): which module and version,
/// what it is, then each access as a short labelled row with new ones marked.
/// A first install shows a switch per row; an update asks a plain yes.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import 'dock_host_access_card.dart';
import 'dock_limits_card.dart';
import 'dock_verified_badge.dart';
import 'dock_withdrawn_note.dart';

/// What the admin agreed to in the sheet.
typedef DockAccessChoice = ({Set<String> approved, bool localNetwork});

const dockInstallConfirmKey = Key('dock-install-confirm');

/// Whether the module runs wasm of its own, which is what the run limits bound.
bool dockRunsCode(api.DockManifest m) =>
    m.extensionPoints.any((p) => p.command != null) ||
    m.schedules.isNotEmpty ||
    m.interceptors.isNotEmpty ||
    m.permissionHooks.isNotEmpty ||
    m.subscriptions.isNotEmpty;

class DockConsentSheet extends StatefulWidget {
  const DockConsentSheet({
    super.key,
    required this.manifest,
    required this.capabilities,
    required this.verified,
    required this.isUpdate,
    required this.approved,
    required this.localNetwork,
    this.installed,
    this.choose = false,
    this.changes = const [],
    this.withdrawnReason,
    this.title,
    this.intro,
    this.confirmLabel,
    this.cancelLabel,
  });

  final api.DockManifest manifest;
  final List<String> capabilities;
  final bool verified;
  final bool isUpdate;

  /// The install being replaced, for the "from" version and the new marks.
  final api.InstalledDockModule? installed;

  /// Shows a switch on every row, starting from [approved].
  final bool choose;
  final Set<String> approved;
  final bool localNetwork;

  /// What an update changed about the module's reach or timer.
  final List<String> changes;

  /// Why the registry withdrew this version, when it did.
  final String? withdrawnReason;
  final String? title;
  final String? intro;
  final String? confirmLabel;
  final String? cancelLabel;

  @override
  State<DockConsentSheet> createState() => _DockConsentSheetState();
}

class _DockConsentSheetState extends State<DockConsentSheet> {
  late final Set<String> _approved = {...widget.approved};
  late bool _localNetwork = widget.localNetwork;
  bool _understood = false;

  api.DockManifest get _manifest => widget.manifest;

  /// Hearing a call reaches people other than the admin, so even a verified module needs the tick (decision 0105).
  bool get _needsTick =>
      widget.capabilities.contains(dockCallAudioCapability) ||
      (!widget.verified && widget.capabilities.isNotEmpty);

  void _toggle(String capability, bool on) => setState(() {
    on ? _approved.add(capability) : _approved.remove(capability);
    if (capability == api.kNetFetchCapability) _localNetwork = false;
  });

  void _confirm() => Navigator.of(
    context,
  ).pop((approved: _approved, localNetwork: _localNetwork));

  @override
  Widget build(BuildContext context) {
    final verb = widget.isUpdate ? 'Update' : 'Install';
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.s16,
        0,
        AppSpacing.s16,
        AppSpacing.s16,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(child: SingleChildScrollView(child: _details(verb))),
          const SizedBox(height: AppSpacing.s16),
          if (_needsTick) ...[
            _acknowledgement(),
            const SizedBox(height: AppSpacing.s16),
          ],
          Row(
            children: [
              Expanded(
                child: AppButton(
                  label: widget.cancelLabel ?? 'Cancel',
                  variant: AppButtonVariant.ghost,
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ),
              const SizedBox(width: AppSpacing.s8),
              Expanded(
                child: AppButton(
                  key: dockInstallConfirmKey,
                  label: widget.confirmLabel ?? verb,
                  variant: AppButtonVariant.primary,
                  disabled: _needsTick && !_understood,
                  onPressed: _confirm,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  String get _versionLine {
    final from = widget.installed?.version;
    final version = from == null || from == _manifest.version
        ? 'v${_manifest.version}'
        : 'v$from to v${_manifest.version}';
    return _manifest.author == null
        ? version
        : '$version · ${_manifest.author}';
  }

  bool _isNew(String capability) =>
      widget.isUpdate &&
      widget.installed != null &&
      !widget.installed!.approvedHostCapabilities.contains(capability);

  Widget _details(String verb) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final lead = widget.intro ?? (widget.isUpdate ? 'New access' : 'Access');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          widget.title ?? '$verb ${_manifest.name}?',
          style: AppText.body.copyWith(
            color: tokens.textPrimary,
            fontWeight: AppWeights.semi,
          ),
        ),
        const SizedBox(height: AppSpacing.s4),
        Text(
          _versionLine,
          style: AppText.caption.copyWith(color: tokens.textSecondary),
        ),
        if (widget.withdrawnReason case final why?) ...[
          const SizedBox(height: AppSpacing.s8),
          DockWithdrawnNote(reason: why),
        ],
        const SizedBox(height: AppSpacing.s8),
        Text(
          _manifest.summary,
          style: AppText.body.copyWith(color: tokens.textPrimary),
        ),
        const SizedBox(height: AppSpacing.s8),
        _standing(tokens),
        const SizedBox(height: AppSpacing.s12),
        if (widget.capabilities.isNotEmpty) ...[
          Text(
            lead,
            style: AppText.caption.copyWith(
              color: tokens.textSecondary,
              fontWeight: AppWeights.semi,
            ),
          ),
          const SizedBox(height: AppSpacing.s4),
          for (final change in widget.changes) _NoteLine(text: change),
          for (final capability in widget.capabilities) ..._rows(capability),
          if (widget.capabilities.contains(dockCallAudioCapability) &&
              _manifest.callAudio != null)
            _CallAudioWords(words: _manifest.callAudio!),
        ] else
          Text(
            dockRunsCode(_manifest)
                ? 'It runs code on your server with no access to your space.'
                : dockNoAccessNote,
            style: AppText.body.copyWith(color: tokens.textSecondary),
          ),
        if (dockRunsCode(_manifest)) ...[
          const SizedBox(height: AppSpacing.s8),
          Text(
            DockLimitsCard.summary(_manifest.runtime.limits),
            style: AppText.caption.copyWith(color: tokens.textSecondary),
          ),
        ],
      ],
    );
  }

  List<Widget> _rows(String capability) {
    final entry = dockHostCapabilities[capability]!;
    final showLocal =
        capability == api.kNetFetchCapability &&
        (_manifest.network?.local ?? false) &&
        (widget.choose ? _approved : widget.capabilities.toSet()).contains(
          capability,
        ) &&
        (widget.choose || widget.localNetwork);
    return [
      _AccessRow(
        label: entry.label,
        description: dockConsentDescription(_manifest, capability),
        isNew: _isNew(capability),
        value: widget.choose ? _approved.contains(capability) : null,
        onChanged: (on) => _toggle(capability, on),
        semanticLabel: '${entry.label} for ${_manifest.name}',
      ),
      if (showLocal)
        _AccessRow(
          label: dockLocalNetworkLabel,
          description: dockLocalNetworkWarning,
          isNew: false,
          value: widget.choose ? _localNetwork : null,
          onChanged: (on) => setState(() => _localNetwork = on),
          semanticLabel: '$dockLocalNetworkLabel for ${_manifest.name}',
        ),
    ];
  }

  Widget _standing(AppTokens tokens) {
    if (widget.verified) {
      final room = AppTouchTargets.of(context)
          ? (AppSizes.rowTouch - AppSizes.icon16) / 2
          : 0.0;
      return Padding(
        padding: EdgeInsets.symmetric(vertical: room),
        child: const Align(
          alignment: Alignment.centerLeft,
          child: DockVerifiedBadge(
            message: 'From the official slim-addons registry.',
            tapToShow: true,
          ),
        ),
      );
    }
    return AppCallout(
      child: Text(
        'Not verified. slim-m has not reviewed this module.',
        style: AppText.body.copyWith(color: tokens.warnText),
      ),
    );
  }

  Widget _acknowledgement() {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => setState(() => _understood = !_understood),
      child: Row(
        children: [
          AppToggle(
            value: _understood,
            onChanged: (v) => setState(() => _understood = v),
            semanticLabel: 'I understand what this module can do',
          ),
          const SizedBox(width: AppSpacing.s12),
          Expanded(
            child: Text(
              'I understand what this module can do',
              style: AppText.body.copyWith(color: tokens.textPrimary),
            ),
          ),
        ],
      ),
    );
  }
}

/// One short sentence for [capability] in the sheet, naming what the manifest declares.
String dockConsentDescription(api.DockManifest manifest, String capability) {
  final entry = dockHostCapabilities[capability]!;
  final details = dockCapabilityDetails(manifest, capability);
  if (capability == dockWebAppCapability) {
    return details.isEmpty
        ? entry.description
        : '${entry.description} Scores it keeps are visible to everyone who opens it.';
  }
  return details.isEmpty ? entry.description : entry.warning(details);
}

class _AccessRow extends StatelessWidget {
  const _AccessRow({
    required this.label,
    required this.description,
    required this.isNew,
    required this.value,
    required this.onChanged,
    required this.semanticLabel,
  });

  final String label;
  final String description;
  final bool isNew;

  /// The switch position, or null for a row that is only read.
  final bool? value;
  final ValueChanged<bool> onChanged;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.s8),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: tokens.borderSubtle)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: AppSpacing.s8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      label,
                      style: AppText.body.copyWith(
                        color: tokens.textPrimary,
                        fontWeight: AppWeights.semi,
                      ),
                    ),
                    if (isNew)
                      const AppBadge(
                        variant: AppBadgeVariant.warn,
                        label: 'New',
                        compact: true,
                      ),
                  ],
                ),
                const SizedBox(height: AppSpacing.s4),
                Text(
                  description,
                  style: AppText.caption.copyWith(color: tokens.textSecondary),
                ),
              ],
            ),
          ),
          if (value != null) ...[
            const SizedBox(width: AppSpacing.s12),
            AppToggle(
              value: value!,
              onChanged: onChanged,
              semanticLabel: semanticLabel,
            ),
          ],
        ],
      ),
    );
  }
}

class _NoteLine extends StatelessWidget {
  const _NoteLine({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.s8),
      child: Text(
        text,
        style: AppText.body.copyWith(color: tokens.textPrimary),
      ),
    );
  }
}

/// The module's own words about the calls it hears, as everyone in a call will see them.
class _CallAudioWords extends StatelessWidget {
  const _CallAudioWords({required this.words});

  final api.DockCallAudio words;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      key: const ValueKey('call-audio-words'),
      padding: const EdgeInsets.only(top: AppSpacing.s8),
      child: AppCallout(
        tone: AppCalloutTone.warn,
        icon: AppIcons.callAudio,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'In the module\'s own words. slim-m cannot check them.',
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
            const SizedBox(height: AppSpacing.s4),
            Text('What it does: ${words.purpose}'),
            const SizedBox(height: AppSpacing.s4),
            Text('What it keeps: ${words.keeps}'),
          ],
        ),
      ),
    );
  }
}
