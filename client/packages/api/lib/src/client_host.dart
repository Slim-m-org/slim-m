// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'client.dart';
import 'client_transport.dart';
import 'models.dart';

Host _host(Object? json) => Host.fromJson(json as Map<String, dynamic>);

HostPage _page(Object? json) {
  final page = json as Map<String, dynamic>;
  return (url: page['url'] as String, seconds: page['seconds'] as int?);
}

/// What the owner of this Space has whoever hosts it do. The server answers
/// 404 where nobody does, and [ConflictException.code] says why not.
extension SlimmApiHost on SlimmApi {
  Future<Host> getHost() async => _host(await send('GET', '/host'));

  /// The page about the plan. It takes [code] while two-factor is on.
  Future<HostPage> openHostPage({
    required String password,
    String? code,
  }) async =>
      _page(
        await send(
          'POST',
          '/host/page',
          body: {'password': password, if (code != null) 'code': code},
        ),
      );

  /// The way to Discord; [text] is what to post, for [HostTripFor.post] only.
  Future<HostPage> startHostTrip(HostTripFor purpose, {String? text}) async =>
      _page(
        await send(
          'POST',
          '/host/trip',
          body: {'for': purpose.word, if (text != null) 'text': text},
        ),
      );

  Future<Host> chooseHostServer(String guild) async =>
      _host(await send('POST', '/host/server', body: {'guild': guild}));

  /// Takes the bot out of the chosen server.
  Future<Host> letHostServerGo() async =>
      _host(await send('DELETE', '/host/server'));

  /// Makes the link for the owner of the Discord server.
  Future<Host> askDiscordOwner() async =>
      _host(await send('POST', '/host/ask'));

  /// [optimizeFiles] only where [HostMove.canOptimizeFiles].
  Future<Host> startHostCopy(
    HostFiles files, {
    bool optimizeFiles = false,
  }) async =>
      _host(
        await send(
          'POST',
          '/host/start',
          body: {
            'files': files.name,
            if (optimizeFiles) 'optimize_files': true,
          },
        ),
      );

  /// Whether who came back from Discord is the owner; [password] only to
  /// replace a way back.
  Future<Host> answerHostPerson({
    required bool isMe,
    String? which,
    String? password,
  }) async =>
      _host(
        await send(
          'POST',
          '/host/me',
          body: {
            'is_me': isMe,
            if (which != null) 'which': which,
            if (password != null) 'password': password,
          },
        ),
      );

  Future<Host> removeHostWayBack({required String password}) async =>
      _host(await send('DELETE', '/host/me', body: {'password': password}));

  /// Has the host look at the Discord server again.
  Future<Host> lookHostAgain() async => _host(await send('POST', '/host/look'));

  /// Whether it was the owner who asked for a new password.
  Future<void> answerHostReset({required bool isMe}) =>
      send('POST', '/host/reset', body: {'is_me': isMe});
}
