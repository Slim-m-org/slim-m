// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Channel settings' name and topic section: `PATCH /channels/{id}`
/// ([api.SlimmApiChannelAdmin]). Split out of the old `manage_channel_sheet`
/// that `channel_settings_screen.dart` replaced; unlike that sheet, this
/// section does not close its screen on a successful save, since the same
/// screen also carries permissions and delete - it reports success with a
/// toast instead (see `docs/design/desktop-vs-mobile.md` rule 6).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../api_failure.dart';
import '../../../entity_name.dart';
import '../../../providers/toasts.dart';
import '../../settings/widgets/settings_draft_guard.dart';
import '../../settings/widgets/settings_field.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/channel_actions.dart';
import '../providers/channel_by_id_provider.dart';

/// Matches the server's own ceiling (`CHANNEL_TOPIC_MAX_CHARS` in
/// `crates/slimm-server/src/http/channels.rs`), so the counter here never
/// disagrees with the length check the request will actually be judged
/// against.
const int channelTopicMaxChars = api.InputLimits.channelTopic;

class ChannelGeneralSection extends ConsumerStatefulWidget {
  const ChannelGeneralSection({
    super.key,
    required this.channel,
    this.rows = const [],
    this.hasTopic = true,
  });

  final Channel channel;

  /// Settings that apply on their own (slow mode, join muted), under the save
  /// button in the same card, so one channel's general settings read as one list.
  final List<Widget> rows;

  final bool hasTopic;

  @override
  ConsumerState<ChannelGeneralSection> createState() =>
      _ChannelGeneralSectionState();
}

class _ChannelGeneralSectionState extends ConsumerState<ChannelGeneralSection> {
  late final _name = TextEditingController(text: widget.channel.name);
  late final _topic = TextEditingController(text: widget.channel.topic ?? '');
  bool _saving = false;
  String? _error;
  // Tracked apart from widget.channel so a save resets "dirty" on its own.
  late String _savedName = widget.channel.name;
  late String _savedTopic = widget.channel.topic ?? '';

  @override
  void dispose() {
    _name.dispose();
    _topic.dispose();
    super.dispose();
  }

  /// Follows an edit made elsewhere in each field that is not being edited here.
  void _followStored(Channel? stored) {
    if (stored == null) return;
    final name = stored.name;
    final topic = stored.topic ?? '';
    final followName = name != _savedName && _name.text.trim() == _savedName;
    final followTopic =
        topic != _savedTopic && _topic.text.trim() == _savedTopic;
    if (!followName && !followTopic) return;
    setState(() {
      if (followName) _name.text = _savedName = name;
      if (followTopic) _topic.text = _savedTopic = topic;
    });
  }

  bool get _dirty =>
      _name.text.trim() != _savedName || _topic.text.trim() != _savedTopic;

  bool get _nameValid => entityNameValid(_name.text);

  bool get _topicValid => inputCharCount(_topic.text) <= channelTopicMaxChars;

  bool get _canSave => !_saving && _dirty && _nameValid && _topicValid;

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final updated = await ref
          .read(channelActionsProvider)
          .update(
            widget.channel.id,
            api.ChannelUpdate(name: _name.text.trim(), topic: _topic.text),
          );
      if (!mounted) return;
      setState(() {
        _savedName = updated.name;
        _savedTopic = updated.topic ?? '';
      });
      ref
          .read(toastsProvider.notifier)
          .show('Channel settings saved.', severity: AppToastSeverity.success);
    } on api.ApiException catch (e, stack) {
      api.reportFailure(api.LogTag.ui, 'save the channel settings', e, stack);
      if (mounted) {
        setState(() => _error = describeApiFailure('save the changes', e));
      }
    } finally {
      // Any escape, not just ApiException, must not wedge "Saving..." on.
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(
      channelByIdProvider(widget.channel.id),
      (_, next) => _followStored(next.valueOrNull),
    );
    return DraftLeaveScope(dirty: _dirty, saving: _saving, child: _card());
  }

  Widget _card() {
    return SettingsSectionCard(
      title: 'General',
      children: [
        SettingsCardBlock(
          children: [
            SettingsField(
              label: 'Name',
              child: AppInput(
                counterMax: entityNameMaxChars,
                controller: _name,
                placeholder: 'Channel name',
                onChanged: (_) => setState(() {}),
                textInputAction: TextInputAction.done,
                // Enter saves, the same as the button below: the owner typed a new name, pressed it, and nothing happened.
                onSubmitted: (_) => _canSave ? unawaited(_save()) : null,
                semanticLabel: 'Channel name',
              ),
            ),
            if (widget.hasTopic)
              SettingsField(
                label: 'Description',
                child: AppInput(
                  counterMax: channelTopicMaxChars,
                  controller: _topic,
                  placeholder: 'What this channel is for',
                  onChanged: (_) => setState(() {}),
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _canSave ? unawaited(_save()) : null,
                  semanticLabel: 'Channel description',
                ),
              ),
            if (_error != null) AppErrorState(message: _error!),
            Align(
              alignment: Alignment.centerRight,
              child: AppButton(
                label: _saving ? 'Saving...' : 'Save changes',
                variant: AppButtonVariant.primary,
                disabled: !_canSave,
                onPressed: _save,
              ),
            ),
          ],
        ),
        ...widget.rows,
      ],
    );
  }
}
