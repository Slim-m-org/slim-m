// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A web app's offer of a picture to save (decision 0149). The page is
/// untrusted: everything it sends is checked here before anything is shown.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:slimm_api/api.dart' as api;

/// What a page posts to offer a picture: `{type, name, png}`, png a base64 string.
const webAppSavePictureMessage = 'slimm:save-picture';

/// What the app posts back: `{type, result}` with a [PictureAnswer] name.
const webAppSavedMessage = 'slimm:saved';

/// What the app posts when the page is shown or hidden: `{type, visible}`.
///
/// A hidden iframe stops drawing but its document stays "visible", so a page that
/// hosts a match must hear it here to hand the match on.
const webAppVisibleMessage = 'slimm:visible';

String pageVisibleJson(bool visible) =>
    jsonEncode({'type': webAppVisibleMessage, 'visible': visible});

/// The most a picture may weigh once decoded.
const maxPictureBytes = 8 * 1024 * 1024;

/// What a PNG may declare, so a small file cannot ask for gigabytes of pixels.
const maxPictureSide = 8192;
const maxPicturePixels = 40 * 1000 * 1000;

/// A base64 string of [maxPictureBytes] is a third longer; anything past this is not read.
const maxPictureChars = (maxPictureBytes ~/ 3 + 1) * 4;

/// The most prompts one page gets in [pictureWindow].
const maxPictureOffers = 6;
const pictureWindow = Duration(minutes: 1);

/// Sends the page one reply; a message may get an early one and then a final one.
typedef PageReply = void Function(PictureAnswer answer);

/// Handles a message from the page, replying through [reply] or not at all.
typedef PageMessageHandler =
    Future<void> Function(Object? data, PageReply reply);

/// The reply as the JSON a page receives: `{type, result}`.
String pageAnswerJson(PictureAnswer answer) =>
    jsonEncode({'type': webAppSavedMessage, 'result': answer.name});

/// [asking] means the prompt is open and the reader has not answered; it is never final.
enum PictureAnswer { asking, saved, cancelled, unavailable }

const _pngSignature = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];

class PictureOffer {
  const PictureOffer({required this.name, required this.png});

  /// A plain file name ending in `.png`.
  final String name;
  final Uint8List png;

  /// The size the header declares, which parsing has already bounded.
  int get width => ByteData.sublistView(png).getUint32(16);
  int get height => ByteData.sublistView(png).getUint32(20);
}

/// The offer in [data], or null when it is not a well-formed one.
PictureOffer? parsePictureOffer(Object? data) {
  if (data is! Map || data['type'] != webAppSavePictureMessage) return null;
  final encoded = data['png'];
  if (encoded is! String || encoded.length > maxPictureChars) return null;
  final png = _decodePng(encoded);
  if (png == null) return null;
  return PictureOffer(name: safePictureName(data['name']), png: png);
}

/// What a native view sends: the same map, as a JSON string.
Object? decodePageMessage(String text) {
  if (text.length > maxPictureChars + 4096) return null;
  try {
    return jsonDecode(text);
  } on FormatException catch (e, st) {
    api.AppLog.swallowed(api.LogTag.net, 'Page message is not JSON', e, st);
    return null;
  }
}

Uint8List? _decodePng(String encoded) {
  // The first 32 characters hold the signature and the IHDR chunk, so junk and huge dimensions are refused undecoded.
  if (encoded.length < 32 || !_hasHeader(_decode(encoded.substring(0, 32)))) {
    return null;
  }
  final bytes = _decode(encoded);
  if (bytes == null || bytes.length > maxPictureBytes) return null;
  return _hasHeader(bytes) ? bytes : null;
}

/// The signature, then IHDR as the first chunk with a sane size.
bool _hasHeader(Uint8List? bytes) {
  if (!_hasSignature(bytes) || bytes!.length < 24) return false;
  final head = ByteData.sublistView(bytes);
  if (head.getUint32(8) != 13 || head.getUint32(12) != 0x49484452) {
    return false;
  }
  final width = head.getUint32(16);
  final height = head.getUint32(20);
  return width > 0 &&
      height > 0 &&
      width <= maxPictureSide &&
      height <= maxPictureSide &&
      width * height <= maxPicturePixels;
}

Uint8List? _decode(String text) {
  try {
    return base64Decode(text);
  } on FormatException catch (e, st) {
    api.AppLog.swallowed(api.LogTag.net, 'Picture is not base64', e, st);
    return null;
  }
}

bool _hasSignature(Uint8List? bytes) {
  if (bytes == null || bytes.length < _pngSignature.length) return false;
  for (var i = 0; i < _pngSignature.length; i++) {
    if (bytes[i] != _pngSignature[i]) return false;
  }
  return true;
}

final _unsafe = RegExp(
  r'[\u0000-\u001F\u007F-\u009F\u200B-\u200F\u202A-\u202E\u2066-\u2069\uFEFF<>:"|?*\\/]',
);
final _reserved = RegExp(
  r'^(con|prn|aux|nul|com[0-9]|lpt[0-9])$',
  caseSensitive: false,
);
const _nameChars = 60;

/// A short plain file name ending in `.png`, whatever the page sent.
String safePictureName(Object? raw) {
  var name = raw is String ? raw : '';
  if (name.length > 400) name = name.substring(0, 400);
  name = name.split(RegExp(r'[\\/]')).last.replaceAll(_unsafe, '');
  name = name.replaceFirst(RegExp(r'\.png$', caseSensitive: false), '');
  name = name.trim().replaceAll(RegExp(r'^\.+|[. ]+$'), '').trim();
  final runes = name.runes.toList();
  if (runes.length > _nameChars) {
    name = String.fromCharCodes(runes.take(_nameChars)).trimRight();
  }
  // A reserved device name stays reserved with any extension on Windows.
  final stem = name.split('.').first;
  if (name.isEmpty) name = 'picture';
  if (_reserved.hasMatch(stem.trim())) name = '${name}_';
  return '$name.png';
}

/// One prompt at a time, and a few in a minute.
class PictureOfferGate {
  PictureOfferGate({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  final _starts = <DateTime>[];
  bool _open = false;

  bool get open => _open;

  /// False while a prompt is open or the page has asked too often.
  bool tryBegin() {
    if (_open) return false;
    final now = _clock();
    _starts.removeWhere((t) => now.difference(t) >= pictureWindow);
    if (_starts.length >= maxPictureOffers) return false;
    _starts.add(now);
    _open = true;
    return true;
  }

  void end() => _open = false;
}

/// Shows the prompt and reports whether Save was pressed.
typedef PictureConfirm = Future<bool> Function(PictureOffer offer);

/// Writes the picture the way the app saves any image; false when the reader cancelled that step.
typedef PictureWrite = Future<bool> Function(PictureOffer offer);

/// Takes a page's offers, one at a time. [handle] answers null for a request it ignores.
class WebAppPictures {
  WebAppPictures({
    required this.confirm,
    required this.write,
    this.onFailed,
    PictureOfferGate? gate,
  }) : _gate = gate ?? PictureOfferGate();

  final PictureConfirm confirm;
  final PictureWrite write;

  /// Told when saving threw, so the reader sees that their press did nothing.
  final void Function(PictureOffer offer)? onFailed;
  final PictureOfferGate _gate;

  /// Replies through [reply]: `asking` once the prompt opens, then the final word. Not an offer, or one already open, gets none.
  Future<void> handle(Object? data, PageReply reply) async {
    if (data is! Map || data['type'] != webAppSavePictureMessage) return;
    if (_gate.open) return;
    if (!_gate.tryBegin()) return reply(PictureAnswer.unavailable);
    final offer = parsePictureOffer(data);
    try {
      if (offer == null) return reply(PictureAnswer.unavailable);
      reply(PictureAnswer.asking);
      if (!await confirm(offer)) return reply(PictureAnswer.cancelled);
      reply(await write(offer) ? PictureAnswer.saved : PictureAnswer.cancelled);
    } on Object catch (e, st) {
      api.AppLog.swallowed(api.LogTag.media, 'Picture save failed', e, st);
      if (offer != null) onFailed?.call(offer);
      reply(PictureAnswer.unavailable);
    } finally {
      _gate.end();
    }
  }
}
