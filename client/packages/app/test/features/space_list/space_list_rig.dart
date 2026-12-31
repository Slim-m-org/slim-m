// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Devices of one person around the official Space that keeps their locked list, for the space list tests.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' hide Device;
import 'package:slimm_app/src/features/accounts/providers/account.dart'
    show originOf;
import 'package:slimm_app/src/features/space_list/providers/space_list_keeper.dart';
import 'package:slimm_app/src/features/space_list/providers/space_list_lock.dart';
import 'package:slimm_app/src/features/space_list/providers/space_list_records.dart';
import 'package:slimm_app/src/features/space_list/providers/space_list_state.dart';
import 'package:slimm_app/src/providers/web_session.dart';
import 'package:slimm_platform/testing.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

const official = 'https://home.example';
const me = 'u-home';
const password = 'correct horse battery';

ListedSpace space(String name, {String username = 'ann'}) => ListedSpace(
  address: Uri.parse('https://${name.toLowerCase()}.example'),
  name: name,
  username: username,
);

final games = space('Games');
final work = space('Work');

/// Quick, and as different as the real one for another password, salt or account.
Future<SpaceListKey> quickKey(
  String password, {
  required String userId,
  required Uint8List salt,
}) async => SpaceListKey(
  salt: salt,
  bytes: Uint8List.fromList([
    for (var i = 0; i < 32; i++)
      Object.hash(password, userId, Object.hashAll(salt), i) & 0xff,
  ]),
);

/// What one Space does behind `/me/space-list`.
class ListServer {
  ListServer({this.password = 'correct horse battery'});

  String password;
  Uint8List? sealed;
  Uint8List? proof;
  int revision = 0;

  /// Every request about a list, as `METHOD path`.
  final asked = <String>[];

  /// Answers in place of the server while set, as one that is away or too old.
  http.Response? Function(http.Request request)? instead;

  /// Runs once, between a device's read and its write.
  Future<void> Function()? beforeNextWrite;

  int get writes => asked.where((a) => a.startsWith('PUT')).length;

  late final SlimmApi api = testApi(answer);

  Future<http.Response> answer(http.Request request) async {
    if (request.url.path.startsWith('/me/space-list')) {
      asked.add('${request.method} ${request.url.path}');
    }
    if (instead?.call(request) case final answer?) return answer;
    switch (request.method) {
      case 'GET':
        return jsonHttpResponse({'revision': sealed == null ? null : revision});
      case 'POST':
        return _open(jsonDecode(request.body) as Map<String, dynamic>);
      case 'DELETE':
        sealed = null;
        return http.Response('', 204);
    }
    final first = beforeNextWrite;
    beforeNextWrite = null;
    await first?.call();
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    final replaces = body['replaces'] as int?;
    final typed = body['password'] as String?;
    if (replaces == null || typed != null) {
      if (typed != password) {
        return jsonHttpResponse({'error': 'that password is not correct'}, 403);
      }
    }
    if (replaces != (sealed == null ? null : revision)) {
      return jsonHttpResponse({'error': 'changed'}, 409);
    }
    sealed = base64Decode(body['sealed'] as String);
    proof = base64Decode(body['proof'] as String);
    revision++;
    return jsonHttpResponse({'revision': revision});
  }

  http.Response _open(Map<String, dynamic> body) {
    final sealed = this.sealed;
    if (sealed == null) {
      return jsonHttpResponse({'sealed': null, 'revision': null});
    }
    final shown = body['proof'] as String?;
    final opens = shown == null
        ? body['password'] == password
        : shown == base64Encode(proof!);
    return opens
        ? jsonHttpResponse({
            'sealed': base64Encode(sealed),
            'revision': revision,
          })
        : jsonHttpResponse({'error': 'that password is not correct'}, 403);
  }

  /// What somebody who runs this server and knows the password can put there.
  Future<void> plant(
    SpaceRecords records, {
    String? password,
    String userId = me,
  }) async {
    final key = await quickKey(
      password ?? this.password,
      userId: userId,
      salt: newSpaceListSalt(),
    );
    await plantWith(key, records, userId);
  }

  Future<void> plantWith(
    SpaceListKey key,
    SpaceRecords records,
    String userId,
  ) async {
    sealed = await lockSpaceList(records, key, userId: userId);
    proof = Uint8List.fromList(key.proof);
    revision++;
  }
}

/// One device: its key store, the accounts on it and its keeper.
class Device {
  Device(
    this.server, {
    List<ListedSpace> signedInTo = const [],
    this.clock,
    this.mode = WebSessionMode.native,
    String officialAddress = official,
  }) : address = Uri.parse(officialAddress) {
    signedInTo.forEach(signIn);
    keeper = start();
  }

  /// The official Space; no other one can be reached from a keeper at all.
  final ListServer server;
  final Uri address;
  final WebSessionMode mode;
  final keys = InMemoryKeyStore();
  String userId = me;
  final spaces = <String, DeviceSpace>{};
  final DateTime Function()? clock;
  late SpaceListKeeper keeper;

  /// The Spaces that must not be left yet, and those that were.
  final busy = <String>{};
  final left = <String>[];

  /// A keeper over what the key store holds, as after a restart.
  SpaceListKeeper start() => keeper = SpaceListKeeper(
    store: SpaceListStore(keys, mode: mode),
    makeKey: quickKey,
    now: clock ?? DateTime.now,
    host: SpaceListHost(
      official: address,
      account: () => spaces[official]?.signedIn ?? false
          ? OfficialAccount(userId: userId, api: server.api)
          : null,
      spaces: () => [...spaces.values],
      leave: (origin) async {
        if (busy.contains(origin)) return false;
        spaces.remove(origin);
        left.add(origin);
        return true;
      },
    ),
  );

  void signIn(ListedSpace space, {bool trial = false}) => signInAs(
    space.address,
    name: space.name,
    username: space.username,
    trial: trial,
  );

  /// Signed in at [address], with what its server says exactly as it says it.
  void signInAs(
    Uri address, {
    required String name,
    required String username,
    bool trial = false,
  }) => spaces[originOf(address)] = DeviceSpace(
    origin: originOf(address),
    address: address,
    signedIn: true,
    username: username,
    name: name,
    trial: trial,
  );

  /// Signed in to [space], whose server has not said yet who that is.
  void signInUnknown(ListedSpace space) => spaces[space.origin] = DeviceSpace(
    origin: space.origin,
    address: space.address,
    signedIn: true,
  );

  /// Signs in to the official Space, as the sign-in screen reports it, and answers what is asked.
  Future<void> signInHome([String typed = password, bool? show = true]) async {
    signIn(space('Home'));
    await keeper.officialSignedIn(space('Home'), typed);
    if (show != null) await keeper.answer(show: show);
  }

  Future<void> signInTo(ListedSpace space) {
    signIn(space);
    return keeper.spaceSignedIn(space);
  }

  List<String> get offered => [for (final s in keeper.offered) s.name];
  Future<String?> get stored => keys.read(spaceListHandle);
}

SpaceRecords listOf(Iterable<ListedSpace> spaces) => SpaceRecords({
  for (final space in spaces)
    spaceKeyOf(space.origin): SpaceRecord.listed(space, 1),
});
