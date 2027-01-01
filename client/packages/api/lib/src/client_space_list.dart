// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'client.dart';
import 'client_transport.dart';

/// The caller's own sealed list of Spaces and the revision a write replaces.
class SealedSpaceList {
  const SealedSpaceList(this.sealed, this.revision);

  final Uint8List sealed;
  final int revision;
}

/// The list of Spaces the official one keeps for the caller, locked by the app (decision 0174).
extension SlimmApiSpaceList on SlimmApi {
  /// Whether the caller keeps a list here. A server that keeps none for
  /// anybody answers 404 ([NotFoundException]).
  Future<bool> keepsSpaceList() async {
    final json = await send('GET', '/me/space-list') as Map<String, dynamic>;
    return json['revision'] != null;
  }

  /// The list, for the [password] or the [proof] it was stored with; null while there is none.
  ///
  /// A wrong one of either is a [ForbiddenException].
  Future<SealedSpaceList?> openSpaceList({
    String? password,
    List<int>? proof,
  }) async {
    final json = await send(
      'POST',
      '/me/space-list/open',
      body: {
        if (password != null) 'password': password,
        if (proof != null) 'proof': base64Encode(proof),
      },
    ) as Map<String, dynamic>;
    final sealed = json['sealed'] as String?;
    final revision = json['revision'] as int?;
    if (sealed == null || revision == null) return null;
    return SealedSpaceList(base64Decode(sealed), revision);
  }

  /// Starts a list, or writes over revision [replaces]; answers the new revision.
  ///
  /// [proof] is what reads it back later without the password. Another device
  /// being faster is a [ConflictException]. Starting one needs the [password].
  Future<int> putSpaceList(
    List<int> sealed, {
    required List<int> proof,
    int? replaces,
    String? password,
  }) async {
    final json = await send(
      'PUT',
      '/me/space-list',
      body: {
        'sealed': base64Encode(sealed),
        'proof': base64Encode(proof),
        if (replaces != null) 'replaces': replaces,
        if (password != null) 'password': password,
      },
    );
    return (json as Map<String, dynamic>)['revision'] as int;
  }

  /// Not an error if there was none.
  Future<void> deleteSpaceList() =>
      send('DELETE', '/me/space-list', expectNoContent: true);
}
