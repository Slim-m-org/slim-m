// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The sheets for starting a conversation: one picks 2 to 9 people for a group
/// DM and may name it, the other also takes a single person.
///
/// Rule 4 of `docs/design/desktop-vs-mobile.md`: a short task with a submit,
/// so a bottom sheet under 600 and a centred dialog above it.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../api_failure.dart';
import '../../../entity_name.dart';
import '../../../ids.dart';
import '../../../routing/routes.dart';
import '../providers/dms.dart' show openDirectMessage;
import '../providers/group_dm.dart';
import 'group_dm_people_list.dart';

const _startTask = 'start the group';
const _openTask = 'start the conversation';

Future<void> showNewGroupDmSheet(BuildContext context) => showAppSheet<void>(
  context,
  builder: (_) => const _NewGroupDmSheet(takesOne: false),
);

/// One person opens the conversation with them, more start a group.
Future<void> showNewConversationSheet(BuildContext context) =>
    showAppSheet<void>(
      context,
      builder: (_) => const _NewGroupDmSheet(takesOne: true),
    );

class _NewGroupDmSheet extends ConsumerStatefulWidget {
  const _NewGroupDmSheet({required this.takesOne});

  final bool takesOne;

  @override
  ConsumerState<_NewGroupDmSheet> createState() => _NewGroupDmSheetState();
}

class _NewGroupDmSheetState extends ConsumerState<_NewGroupDmSheet> {
  final _picked = <String>{};
  final _name = TextEditingController();
  final _createId = RetryId(newChannelId);
  bool _submitting = false;
  String? _error;

  /// Others besides the caller, so the group holds this many plus one.
  static const _maxOthers = groupDmMaxPeople - 1;
  static const _minOthers = groupDmMinPeople - 1;

  /// A single person is a pair, which has no name of its own.
  bool get _isPair => widget.takesOne && _picked.length < _minOthers;
  int get _needed => widget.takesOne ? 1 : _minOthers;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  bool get _nameOk => _name.text.trim().isEmpty || entityNameValid(_name.text);
  bool get _canSubmit =>
      !_submitting && _picked.length >= _needed && (_isPair || _nameOk);

  String get _buttonLabel {
    if (_submitting) return 'Starting...';
    if (_isPair) return _picked.isEmpty ? 'Pick someone' : 'Start conversation';
    if (_picked.length < _minOthers) {
      return 'Pick ${_minOthers - _picked.length} more';
    }
    if (!_nameOk) return 'Name is too long';
    return 'Start group with ${_picked.length + 1} people';
  }

  Future<void> _submit() async {
    setState(() {
      _submitting = true;
      _error = null;
    });
    final container = ProviderScope.containerOf(context, listen: false);
    final router = GoRouter.of(context);
    final userIds = _picked.toList();
    final pair = _isPair;
    final task = pair ? _openTask : _startTask;
    try {
      final id = pair
          ? await openDirectMessage(container, userIds.single)
          : await _createGroup(container, userIds);
      if (!mounted) return;
      dismissAppSheet<void>(context);
      router.go(Routes.channel(id));
    } on api.ApiException catch (e, stack) {
      api.reportFailure(api.LogTag.ui, task, e, stack);
      if (mounted) {
        setState(
          () => _error = e is api.ForbiddenException
              ? describeGroupDmFailure(task, e)
              : describeApiFailure(task, e),
        );
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<String> _createGroup(
    ProviderContainer container,
    List<String> userIds,
  ) {
    final name = _name.text.trim().isEmpty ? null : _name.text.trim();
    return createGroupDm(
      container,
      userIds,
      id: _createId.forRequest((
        people: (userIds.toList()..sort()).join(','),
        name: name,
      )),
      name: name,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.s8,
        0,
        AppSpacing.s8,
        AppSpacing.s16,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AppSheetHeader(
              widget.takesOne ? 'New message' : 'New group message',
              caption: widget.takesOne
                  ? 'Pick one person, or up to $_maxOthers for a group.'
                  : 'Pick $_minOthers to $_maxOthers people. Up to '
                        '$groupDmMaxPeople can be in a group, you included.',
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.s8,
                AppSpacing.s12,
                AppSpacing.s8,
                AppSpacing.s12,
              ),
            ),
            GroupDmPeopleList(
              exclude: const {},
              selected: _picked,
              full: _picked.length >= _maxOthers,
              onTap: (id) => setState(() {
                if (!_picked.remove(id)) _picked.add(id);
              }),
            ),
            if (!_isPair) ...[
              const SizedBox(height: AppSpacing.s12),
              _inset(
                AppInput(
                  counterMax: entityNameMaxChars,
                  controller: _name,
                  placeholder: 'Group name (optional)',
                  semanticLabel: 'Group name',
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: AppSpacing.s8),
              _inset(AppErrorState(message: _error!)),
            ],
            const SizedBox(height: AppSpacing.s12),
            _inset(
              AppButton(
                label: _buttonLabel,
                // A dimmed primary leaves its dark label low-contrast on the dark theme.
                variant: _canSubmit
                    ? AppButtonVariant.primary
                    : AppButtonVariant.secondary,
                full: true,
                disabled: !_canSubmit,
                onPressed: _submit,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Rows carry their own 8dp inset, so everything else steps in to meet their content edge.
  Widget _inset(Widget child) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s8),
    child: child,
  );
}
