// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The clips a call member can play, as a grid of small tiles in the
/// soundboard menu, with a search over them once they are many.
///
/// Playing only asks the server to tell the call; the sound comes back as an
/// event every client in the call, this one included, plays for itself. The
/// server's one play per person every 3 seconds shows as the tiles resting,
/// the way slow mode rests Send, never as an error.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/run_guarded.dart';
import '../providers/soundboard_actions.dart';
import '../providers/soundboard_clips.dart';
import 'soundboard_clip_grid.dart';
import 'soundboard_volume_row.dart';

/// The popover's width: three tiles across, each wide enough for a starter
/// clip's name.
const double soundboardMenuWidth = 288;

/// How long the server makes one person wait between plays (decision 0118).
const soundboardPlayCooldown = Duration(seconds: 3);

class SoundboardPicker extends ConsumerStatefulWidget {
  const SoundboardPicker({super.key, required this.channelId});

  final String channelId;

  @override
  ConsumerState<SoundboardPicker> createState() => _SoundboardPickerState();
}

class _SoundboardPickerState extends ConsumerState<SoundboardPicker>
    with GuardedActionState<SoundboardPicker> {
  final _search = TextEditingController();
  final _scroll = ScrollController();
  Timer? _cooldown;

  bool get _resting => _cooldown?.isActive ?? false;

  void _rest(Duration wait) {
    _cooldown?.cancel();
    setState(() {
      _cooldown = Timer(wait, () {
        if (mounted) setState(() {});
      });
    });
  }

  @override
  void dispose() {
    _cooldown?.cancel();
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _play(api.SoundClip clip) async {
    if (_resting) return;
    _rest(soundboardPlayCooldown);
    final ok = await guard(
      whatFailed: 'play ${api.notForLog(clip.name)}',
      action: () async {
        try {
          await ref
              .read(soundboardActionsProvider)
              .play(widget.channelId, clip.id);
        } on api.RateLimitedException catch (e) {
          // The server is still counting an earlier play: that is the rest already shown.
          if (mounted) _rest(e.retryAfter ?? soundboardPlayCooldown);
        }
      },
    );
    if (!ok && mounted) setState(() => _cooldown?.cancel());
  }

  /// Another search starts at its best match, not where the last one was scrolled to.
  void _searchFor(String _) {
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {});
  }

  void _sayFailed(({String id, bool wasLoaded})? failed) {
    for (final clip in ref.read(soundClipsProvider).valueOrNull ?? const []) {
      if (clip.id != failed?.id) continue;
      setActionError(
        failed!.wasLoaded
            ? 'This device could not play ${clip.name}.'
            : 'Could not load ${clip.name}. Try again.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final clips = ref.watch(soundClipsProvider);
    ref.listen(failedClipProvider, (_, failed) => _sayFailed(failed));
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return AppAsyncView<List<api.SoundClip>>(
      value: AppAsyncState(data: clips.valueOrNull, error: clips.error),
      center: false,
      errorMessage: 'Could not load the soundboard.',
      onRetry: () => ref.invalidate(soundClipsProvider),
      data: (context, list) {
        if (list.isEmpty) {
          return AppMenuControl(
            child: Text(
              'No clips yet. An admin can add some in Space settings.',
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
          );
        }
        final searchable = list.length > soundboardSearchFrom;
        final shown = searchable ? soundClipsNamed(list, _search.text) : list;
        // A phone's keyboard is put away with the same key, which must not play a sound.
        final playsOnEnter =
            !identical(shown, list) &&
            shown.isNotEmpty &&
            !AppTouchTargets.of(context);
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (searchable)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.s4,
                  AppSpacing.s4,
                  AppSpacing.s4,
                  AppSpacing.s8,
                ),
                child: AppInput(
                  controller: _search,
                  placeholder: 'Search clips',
                  semanticLabel: 'Search clips',
                  icon: Icon(
                    AppIcons.search,
                    size: AppSizes.icon16,
                    color: tokens.textSecondary,
                  ),
                  onChanged: _searchFor,
                  onSubmitted: (_) {
                    if (playsOnEnter) unawaited(_play(shown.first));
                  },
                ),
              ),
            if (actionError != null)
              AppMenuControl(
                child: AppErrorState(
                  message: actionError!,
                  onDismiss: clearActionError,
                ),
              ),
            SoundboardClipGrid(
              clips: list,
              shown: shown,
              scroll: _scroll,
              highlightFirst: playsOnEnter,
              resting: _resting,
              onPlay: (clip) => unawaited(_play(clip)),
            ),
            const SizedBox(height: AppSpacing.s4),
            const SoundboardVolumeRow(),
          ],
        );
      },
    );
  }
}
