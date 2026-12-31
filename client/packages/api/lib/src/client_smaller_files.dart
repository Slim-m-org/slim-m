// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'client.dart';
import 'client_transport.dart';
import 'models.dart';

/// Making the stored files smaller, once and by hand. While it checks or runs,
/// poll [getSmallerFiles].
extension SlimmApiSmallerFiles on SlimmApi {
  Future<SmallerFiles> getSmallerFiles() async {
    final json = await send('GET', '/space/storage/smaller');
    return SmallerFiles.fromJson(json as Map<String, dynamic>);
  }

  /// Finds out what it would save, and changes nothing.
  Future<SmallerFiles> checkSmallerFiles(SmallerFilesScope scope) async {
    final json = await send(
      'POST',
      '/space/storage/smaller/check',
      body: {'scope': scope.name},
    );
    return SmallerFiles.fromJson(json as Map<String, dynamic>);
  }

  /// Begins with what was checked as [turn], or goes on with it after a pause.
  /// The originals are deleted for good. Refused once somebody checked again.
  /// After a pause it goes on with the kinds of files it was begun with.
  Future<SmallerFiles> startSmallerFiles(
    int turn, {
    required bool pictures,
    required bool videos,
  }) async {
    final json = await send(
      'POST',
      '/space/storage/smaller/start',
      body: {'turn': turn, 'pictures': pictures, 'videos': videos},
    );
    return SmallerFiles.fromJson(json as Map<String, dynamic>);
  }

  /// Pauses, or stops a check.
  Future<SmallerFiles> pauseSmallerFiles() async {
    final json = await send('POST', '/space/storage/smaller/pause');
    return SmallerFiles.fromJson(json as Map<String, dynamic>);
  }
}
