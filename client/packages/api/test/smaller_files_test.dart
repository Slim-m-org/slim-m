// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The routes that make stored files smaller, and what a screen reads.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_test_support/slimm_test_support.dart';
import 'package:test/test.dart';

Map<String, Object?> _amount(int files, int bytes) => {
      'files': files,
      'bytes': bytes,
    };

Map<String, Object?> _said(String? state, {Object? found}) => {
      'state': state,
      'turn': 7,
      'scope': 'copied',
      'has_copied_files': true,
      'has_video_transcoder': true,
      'pictures': false,
      'videos': true,
      'found': found,
      'total': 18,
      'looked': 4,
      'made': 3,
      'saved_bytes': 640,
      'waiting_for': 'copy',
    };

void main() {
  test('each step has its route and reads the same answer', () async {
    final asked = <(String, String, String)>[];
    final api = testApi((http.Request request) async {
      asked.add((request.method, request.url.path, request.body));
      return jsonHttpResponse(_said('running'));
    });
    addTearDown(api.close);

    final said = await api.getSmallerFiles();
    await api.checkSmallerFiles(SmallerFilesScope.copied);
    await api.startSmallerFiles(said.turn, pictures: true, videos: false);
    await api.pauseSmallerFiles();

    expect(said.state, SmallerFilesState.running);
    expect(said.scope, SmallerFilesScope.copied);
    expect((said.total, said.looked, said.made), (18, 4, 3));
    expect((said.savedBytes, said.waitingFor), (640, 'copy'));
    expect(said.found, isNull);
    expect((said.hasVideoTranscoder, said.pictures, said.videos),
        (true, false, true));
    expect(asked.map((one) => '${one.$1} ${one.$2}'), [
      'GET /space/storage/smaller',
      'POST /space/storage/smaller/check',
      'POST /space/storage/smaller/start',
      'POST /space/storage/smaller/pause',
    ]);
    expect(jsonDecode(asked[1].$3), {'scope': 'copied'});
    expect(jsonDecode(asked[2].$3),
        {'turn': 7, 'pictures': true, 'videos': false});
  });

  test('a server from before videos means pictures', () {
    final json = _said('running')
      ..removeWhere(
        (key, _) =>
            {'has_video_transcoder', 'pictures', 'videos'}.contains(key),
      );
    final said = SmallerFiles.fromJson(json);
    expect((said.hasVideoTranscoder, said.pictures, said.videos),
        (false, true, false));
  });

  test('what a check found is read, and no check at all is null', () {
    final json = {
      'pictures': _amount(18, 1200),
      'videos': _amount(2, 9000),
      'sounds': _amount(0, 0),
      'others': _amount(1, 5),
      'originals': _amount(3, 700),
      'tried': 18,
      'saves_from': 300,
      'saves_to': 400,
      'takes_seconds': 60,
      'is_worth_it': true,
      'video_estimate': null,
    };
    SmallerFilesFound read(Object found) =>
        SmallerFiles.fromJson(_said('checked', found: found)).found!;
    final found = read(json);
    expect((found.pictures.files, found.pictures.bytes), (18, 1200));
    expect((found.originals.files, found.originals.bytes), (3, 700));
    final pictures = found.ofPictures;
    expect((pictures.tried, pictures.takesSeconds), (18, 60));
    expect((pictures.savesFrom, pictures.savesTo), (300, 400));
    expect(pictures.isWorthIt, isTrue);
    expect(found.ofVideos, isNull);
    final videos = read({
      ...json,
      'video_estimate': {
        'tried': 2,
        'saves_from': 4000,
        'saves_to': 5000,
        'takes_seconds': 7200,
        'is_worth_it': false,
      },
    }).ofVideos!;
    expect((videos.tried, videos.savesFrom, videos.savesTo), (2, 4000, 5000));
    expect((videos.takesSeconds, videos.isWorthIt), (7200, false));
    expect(SmallerFiles.fromJson(_said(null)).state, isNull);
  });

  test('a file is saved under the ending it is stored in', () {
    String saved(String filename, String type) => Attachment(
          id: 'a',
          filename: filename,
          contentType: type,
          size: 1,
        ).savedName;
    expect(saved('a.b.PNG', 'image/jpeg'), 'a.b.jpg');
    expect(saved('scan.tiff', 'image/png'), 'scan.png');
    expect(saved('clip.webm', 'video/mp4'), 'clip.mp4');
    for (final (name, type) in [
      ('a.JPG', 'image/jpeg'),
      ('a.png', 'image/png'),
      ('no ending', 'image/jpeg'),
      ('.png', 'image/jpeg'),
      ('v1.2', 'image/jpeg'),
      ('a.webp', 'image/webp'),
      ('IMG_1.MOV', 'video/mp4'),
      ('clip.webm', 'video/webm'),
    ]) {
      expect(saved(name, type), name);
    }
  });

  test('only a server that knows the file quality is told one', () {
    final older = DiscordImportOptions.fromJson({'files': true});
    expect(older.optimizeFiles, isNull);
    expect(older.toJson(), isNot(contains('optimize_files')));
    final newer = DiscordImportOptions.fromJson({'optimize_files': false});
    expect(newer.toJson(), containsPair('optimize_files', false));
  });

  test('a report says what smaller pictures saved, and an old one nothing', () {
    final json = {
      'channels': 1,
      'messages': 2,
      'people': 3,
      'seconds': 4,
      'differences': <Object>[],
    };
    final old = DiscordImportReport.fromJson(json);
    expect((old.smallerPictures, old.smallerSavedBytes), (0, 0));
    final report = DiscordImportReport.fromJson({
      ...json,
      'smaller_pictures': 1204,
      'smaller_saved_bytes': 1300,
    });
    expect((report.smallerPictures, report.smallerSavedBytes), (1204, 1300));
  });
}
