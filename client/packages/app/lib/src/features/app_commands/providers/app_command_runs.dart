// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The commands this client ran and has not seen answered, and the names of
/// the ones it ran lately, for the line above a private answer.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../api_failure.dart';
import '../../../providers/providers.dart';
import '../../messages/providers/pending_interactions.dart';
import '../../../providers/session_scope.dart';

/// How long a run waits for its bot. A bot has 3 seconds to say it is on it.
const Duration appCommandTimeout = Duration(seconds: 5);

/// One command, ready to go.
class AppCommandCall {
  const AppCommandCall({
    required this.channelId,
    required this.command,
    required this.name,
    this.options = const [],
    this.targetId,
  });

  final String channelId;
  final api.AppCommand command;

  /// With its subcommand, as shown to people.
  final String name;
  final List<api.AppCommandValue> options;

  /// The person or message a menu command was used on.
  final String? targetId;

  String get key => '$channelId|${command.id}|$name|${targetId ?? ''}';

  /// A menu command is a phrase; a typed one keeps its slash.
  String get shownName =>
      command.kind == api.AppCommandKind.chat ? '/$name' : name;
}

class AppCommandRun {
  const AppCommandRun({required this.id, required this.call, this.failure});

  final String id;
  final AppCommandCall call;

  /// Why it did not work, in words for the person; null while it is waited for.
  final String? failure;
}

class AppCommandRunsController extends PendingInteractions<AppCommandRun> {
  AppCommandRunsController(this._ref, {Duration timeout = appCommandTimeout})
    : super(_ref, timeout);

  final Ref _ref;

  @override
  String idOf(AppCommandRun value) => value.id;

  @override
  bool isPending(AppCommandRun value) => value.failure == null;

  @override
  AppCommandRun failed(AppCommandRun current, String failure) =>
      AppCommandRun(id: current.id, call: current.call, failure: failure);

  /// Sends [call]. Running it again while the bot is still busy with the last
  /// one is a run of its own.
  Future<void> run(AppCommandCall call) => start(
    call.key,
    replacePending: true,
    pending: (id) => AppCommandRun(id: id, call: call),
    send: (id) {
      _ref.read(usedCommandNamesProvider.notifier).remember(id, call.shownName);
      return _ref
          .read(apiProvider)
          .runAppCommand(
            channelId: call.channelId,
            commandId: call.command.id,
            id: id,
            options: call.options,
            targetId: call.targetId,
          );
    },
    describe: (e) => _describe(call, e),
  );

  /// [run] for a form that shows a refusal itself: the reason, or null once
  /// the bot has the command.
  Future<String?> runFromForm(AppCommandCall call) async {
    await run(call);
    final refused = mounted ? state[call.key]?.failure : null;
    if (refused != null) dismissKey(call.key);
    return refused;
  }

  String _describe(AppCommandCall call, api.ApiException e) => switch (e) {
    api.NotFoundException() => '${call.shownName} is no longer available here.',
    // The server's own sentence names the option or the bot.
    api.BadRequestException(:final message) => message,
    api.ConflictException(:final message) => message,
    _ => describeApiFailure('run ${api.notForLog(call.shownName)}', e),
  };

  void dismiss(AppCommandRun run) => dismissKey(run.call.key);
}

/// Not `autoDispose`: a run is waited for while its channel is off screen.
final appCommandRunsProvider =
    StateNotifierProvider<AppCommandRunsController, Map<String, AppCommandRun>>(
      (ref) {
        followSession(ref);
        return AppCommandRunsController(ref);
      },
    );

/// How many names are kept; a private answer follows its command closely.
const int _keptNames = 50;

/// The shown name of each command this client sent, by the id an answer to it names.
class UsedCommandNames extends Notifier<Map<String, String>> {
  @override
  Map<String, String> build() {
    followSession(ref);
    return const {};
  }

  void remember(String id, String name) {
    final kept = {...state, id: name};
    if (kept.length > _keptNames) kept.remove(kept.keys.first);
    state = kept;
  }

  /// A command typed as text: [text] was the message sent as [id].
  void rememberTyped(String id, String text) {
    final name = text.trimLeft().split(RegExp(r'\s')).first;
    if (name.length > 1) remember(id, name);
  }
}

final usedCommandNamesProvider =
    NotifierProvider<UsedCommandNames, Map<String, String>>(
      UsedCommandNames.new,
    );
