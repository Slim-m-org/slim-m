// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One setting that is a row of a card and saves on its own: it shows the
/// tapped value at once, says "Saved", and goes back with the reason when the
/// server refuses.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../widgets/load_error_block.dart';
import '../../../widgets/optimistic_setting_state.dart';
import '../../../widgets/run_guarded.dart';
import 'settings_save_feedback.dart';

class OptimisticSettingRow<S, V extends Object> extends ConsumerStatefulWidget {
  const OptimisticSettingRow({
    super.key,
    required this.source,
    required this.read,
    required this.write,
    required this.whatFailed,
    required this.row,
    this.loading,
    this.loadError,
  });

  /// What the row reads, and reads again after a save.
  final AutoDisposeFutureProvider<S> source;

  /// Null hides the row, for a server without the setting.
  final V? Function(S served) read;

  /// Takes a container because the pane can close before the server answers.
  final Future<void> Function(ProviderContainer container, S served, V value)
  write;

  /// Finishes "Could not ..." when the save is refused.
  final String whatFailed;

  /// Draws the control; [onChanged] is null while a save is in flight.
  final Widget Function(V value, ValueChanged<V>? onChanged) row;

  /// Stands in until the first answer.
  final Widget? loading;

  /// Said with a retry when the first answer failed; null leaves that to a neighbour.
  final String? loadError;

  @override
  ConsumerState<OptimisticSettingRow<S, V>> createState() =>
      _OptimisticSettingRowState<S, V>();
}

class _OptimisticSettingRowState<S, V extends Object>
    extends ConsumerState<OptimisticSettingRow<S, V>>
    with
        GuardedActionState<OptimisticSettingRow<S, V>>,
        OptimisticSettingState<OptimisticSettingRow<S, V>, V> {
  Future<void> _set(S served, V next) {
    final onScreen = optimistic ?? widget.read(served);
    if (saving || next == onScreen) return Future.value();
    final container = ProviderScope.containerOf(context, listen: false);
    return saveOptimistic(
      next,
      whatFailed: widget.whatFailed,
      action: () => widget.write(container, served, next),
      refresh: widget.source,
    );
  }

  @override
  Widget build(BuildContext context) {
    final answer = ref.watch(widget.source);
    ref.listen(widget.source, (_, next) => retireOptimistic(next));
    final served = answer.valueOrNull;
    final current = optimistic ?? (served == null ? null : widget.read(served));
    if (served == null || current == null) return _unread(answer);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        widget.row(
          current,
          saving ? null : (next) => unawaited(_set(served, next)),
        ),
        SettingsSaveFeedback(
          tick: successTick,
          error: actionError,
          onDismissError: clearActionError,
          inCard: true,
        ),
      ],
    );
  }

  Widget _unread(AsyncValue<S> answer) {
    final message = widget.loadError;
    if (answer.hasError && message != null) {
      return LoadErrorBlock(
        message: message,
        onRetry: () => ref.invalidate(widget.source),
      );
    }
    final loading = answer.isLoading ? widget.loading : null;
    return loading ?? const SizedBox.shrink();
  }
}
