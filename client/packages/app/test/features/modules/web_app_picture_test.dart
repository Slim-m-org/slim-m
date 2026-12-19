// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a web app may offer to save (decision 0149): an untrusted page's
/// message is checked, named safely, rate limited and answered.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/modules/providers/web_app_picture.dart';

const onePixel =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwACh'
    'wGA60e6kgAAAABJRU5ErkJggg==';

Map<String, Object?> offer({Object? name = 'art', Object? png = onePixel}) => {
  'type': webAppSavePictureMessage,
  'name': name,
  'png': png,
};

/// A PNG-looking buffer of [length] bytes with an IHDR declaring [width] by [height].
String pngOf(int length, {int width = 1, int height = 1, bool ihdr = true}) {
  final bytes = Uint8List(length)
    ..setRange(0, 8, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  if (ihdr && length >= 24) {
    ByteData.sublistView(bytes)
      ..setUint32(8, 13)
      ..setUint32(12, 0x49484452)
      ..setUint32(16, width)
      ..setUint32(20, height);
  }
  return base64Encode(bytes);
}

void main() {
  group('parsePictureOffer', () {
    test('takes a PNG and names it', () {
      final parsed = parsePictureOffer(offer());
      expect(parsed?.name, 'art.png');
      expect(parsed?.png.length, greaterThan(8));
    });

    test('refuses a wrong type, a missing png and a non string png', () {
      expect(parsePictureOffer({'type': 'x', 'png': onePixel}), isNull);
      expect(parsePictureOffer({'type': webAppSavePictureMessage}), isNull);
      expect(parsePictureOffer(offer(png: [1, 2, 3])), isNull);
      expect(parsePictureOffer('slimm:save-picture'), isNull);
    });

    test('refuses a bad signature, junk and short data', () {
      expect(
        parsePictureOffer(offer(png: base64Encode(Uint8List(64)))),
        isNull,
      );
      expect(parsePictureOffer(offer(png: 'not base64 at all!!')), isNull);
      expect(parsePictureOffer(offer(png: pngOf(8).substring(0, 8))), isNull);
      expect(parsePictureOffer(offer(png: '')), isNull);
    });

    test('refuses a huge, a zero and a truncated header', () {
      expect(
        parsePictureOffer(offer(png: pngOf(64, width: 30000, height: 30000))),
        isNull,
      );
      expect(parsePictureOffer(offer(png: pngOf(64, width: 8193))), isNull);
      expect(
        parsePictureOffer(offer(png: pngOf(64, width: 8192, height: 8192))),
        isNull,
      );
      expect(parsePictureOffer(offer(png: pngOf(64, width: 0))), isNull);
      expect(parsePictureOffer(offer(png: pngOf(64, height: 0))), isNull);
      expect(parsePictureOffer(offer(png: pngOf(64, ihdr: false))), isNull);
      expect(parsePictureOffer(offer(png: pngOf(20))), isNull);
      expect(
        parsePictureOffer(offer(png: pngOf(64, width: 8192, height: 4000))),
        isNotNull,
      );
    });

    test('takes exactly the limit and refuses a byte more', () {
      expect(parsePictureOffer(offer(png: pngOf(maxPictureBytes))), isNotNull);
      expect(parsePictureOffer(offer(png: pngOf(maxPictureBytes + 1))), isNull);
    });

    test('refuses a string far past the limit without reading it', () {
      expect(
        parsePictureOffer(offer(png: 'iVBORw0KGgo${'A' * 20000000}')),
        isNull,
      );
    });
  });

  group('safePictureName', () {
    test('keeps a plain name and adds the extension once', () {
      expect(safePictureName('Collage'), 'Collage.png');
      expect(safePictureName('Collage.PNG'), 'Collage.png');
      expect(safePictureName('my drawing 2'), 'my drawing 2.png');
    });

    test('drops paths, leading dots and control characters', () {
      expect(safePictureName('../../etc/passwd'), 'passwd.png');
      expect(safePictureName(r'C:\Users\x\evil'), 'evil.png');
      expect(safePictureName('.bashrc'), 'bashrc.png');
      expect(safePictureName('...'), 'picture.png');
      expect(safePictureName('a\u0000b\nc\u007F'), 'abc.png');
      expect(safePictureName('x\u202Egnp.exe'), 'xgnp.exe.png');
    });

    test('drops characters Windows refuses and trailing dots and spaces', () {
      expect(safePictureName('a<b>c:d"e|f?g*h'), 'abcdefgh.png');
      expect(safePictureName('name. . '), 'name.png');
    });

    test('renames reserved Windows device names', () {
      for (final name in ['CON', 'nul', 'Aux.txt', 'COM1', 'lpt9', 'PRN.png']) {
        final safe = safePictureName(name);
        expect(safe, endsWith('_.png'), reason: name);
      }
      expect(safePictureName('console'), 'console.png');
    });

    test('shortens a long name and falls back for anything else', () {
      expect(safePictureName('a' * 500).length, 64);
      expect(safePictureName(null), 'picture.png');
      expect(safePictureName(42), 'picture.png');
      expect(safePictureName(''), 'picture.png');
    });
  });

  group('PictureOfferGate', () {
    test('lets one prompt through at a time', () {
      final gate = PictureOfferGate();
      expect(gate.tryBegin(), isTrue);
      expect(gate.tryBegin(), isFalse);
      gate.end();
      expect(gate.tryBegin(), isTrue);
    });

    test('limits how many a minute and forgets them after it', () {
      var now = DateTime(2026);
      final gate = PictureOfferGate(clock: () => now);
      for (var i = 0; i < maxPictureOffers; i++) {
        expect(gate.tryBegin(), isTrue);
        gate.end();
      }
      expect(gate.tryBegin(), isFalse);
      now = now.add(pictureWindow);
      expect(gate.tryBegin(), isTrue);
    });
  });

  group('WebAppPictures', () {
    late List<PictureOffer> confirmed;
    late List<PictureOffer> written;
    late List<PictureOffer> failed;
    var press = true;
    var cancelWrite = false;
    var writeThrows = false;
    Future<bool> Function(PictureOffer)? confirmHook;

    late List<PictureAnswer> replies;

    Future<PictureAnswer?> run(WebAppPictures p, Object? data) async {
      replies = [];
      await p.handle(data, replies.add);
      return replies.isEmpty ? null : replies.last;
    }

    WebAppPictures make({PictureOfferGate? gate}) => WebAppPictures(
      gate: gate,
      confirm: (offer) async {
        confirmed.add(offer);
        return confirmHook != null ? confirmHook!(offer) : press;
      },
      write: (offer) async {
        if (writeThrows) throw StateError('disk');
        written.add(offer);
        return !cancelWrite;
      },
      onFailed: failed.add,
    );

    setUp(() {
      confirmed = [];
      written = [];
      failed = [];
      press = true;
      cancelWrite = false;
      writeThrows = false;
      confirmHook = null;
    });

    test('saves only after the prompt says yes', () async {
      final pictures = make();
      expect(await run(pictures, offer()), PictureAnswer.saved);
      expect(replies, [PictureAnswer.asking, PictureAnswer.saved]);
      expect(written.single.name, 'art.png');
    });

    test('a cancelled prompt writes nothing', () async {
      press = false;
      expect(await run(make(), offer()), PictureAnswer.cancelled);
      expect(replies, [PictureAnswer.asking, PictureAnswer.cancelled]);
      expect(written, isEmpty);
    });

    test('a cancelled save dialog answers cancelled', () async {
      cancelWrite = true;
      expect(await run(make(), offer()), PictureAnswer.cancelled);
    });

    test('an invalid offer never reaches the prompt', () async {
      final pictures = make();
      expect(
        await run(pictures, offer(png: 'AAAA')),
        PictureAnswer.unavailable,
      );
      expect(confirmed, isEmpty);
      expect(written, isEmpty);
    });

    test('other messages get no answer', () async {
      final pictures = make();
      expect(await run(pictures, 'slimm:leave'), isNull);
      expect(await run(pictures, {'type': 'other'}), isNull);
      expect(await run(pictures, null), isNull);
    });

    test('a failed write is reported and answered unavailable', () async {
      writeThrows = true;
      expect(await run(make(), offer()), PictureAnswer.unavailable);
      expect(failed.single.name, 'art.png');
    });

    test('later requests are ignored while a prompt is open', () async {
      final pictures = make();
      final pending = Completer<bool>();
      confirmHook = (_) => pending.future;
      final firstReplies = <PictureAnswer>[];
      final first = pictures.handle(offer(), firstReplies.add);
      expect(await run(pictures, offer(name: 'two')), isNull);
      pending.complete(true);
      await first;
      expect(firstReplies, [PictureAnswer.asking, PictureAnswer.saved]);
      expect(confirmed, hasLength(1));
      expect(await run(pictures, offer(name: 'three')), PictureAnswer.saved);
    });

    test('a flood is answered unavailable once the limit is spent', () async {
      final pictures = make();
      final answers = [
        for (var i = 0; i < maxPictureOffers + 3; i++)
          await run(pictures, offer()),
      ];
      expect(
        answers.where((a) => a == PictureAnswer.saved),
        hasLength(maxPictureOffers),
      );
      expect(answers.last, PictureAnswer.unavailable);
    });
  });

  test('a native message is decoded from its JSON text', () {
    expect((decodePageMessage(jsonEncode(offer())) as Map)['name'], 'art');
    expect(decodePageMessage('{nope'), isNull);
    expect(decodePageMessage('x' * (maxPictureChars + 5000)), isNull);
    expect(jsonDecode(pageAnswerJson(PictureAnswer.saved)), {
      'type': webAppSavedMessage,
      'result': 'saved',
    });
  });
}
