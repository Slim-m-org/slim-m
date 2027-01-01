// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the picture cache may keep of a picture: its name and its pixels, not
/// the file they came from. See "Pictures in memory" in docs/internals.md.
library;

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

final _names = Expando<String>('picture name');

/// Says which file [bytes] are, so the same file read again finds the picture
/// already decoded. [name] must belong to one Space and one unchanging file.
void namePicture(Uint8List bytes, String name) => _names[bytes] = name;

/// Stands for one file in the picture cache without holding it.
@immutable
sealed class PictureKey {
  const PictureKey();

  factory PictureKey.of(Uint8List bytes, {String? name}) {
    final known = name ?? _names[bytes];
    return known == null
        ? _UnnamedPicture(bytes)
        : _NamedPicture(known, bytes.length);
  }
}

class _NamedPicture extends PictureKey {
  const _NamedPicture(this.name, this.length);

  final String name;

  /// A preview the server could not make yet is answered with the original under the same name.
  final int length;

  @override
  bool operator ==(Object other) =>
      other is _NamedPicture && other.name == name && other.length == length;

  @override
  int get hashCode => Object.hash(name, length);
}

/// A file nobody named is known by its bytes for as long as somebody else holds them.
class _UnnamedPicture extends PictureKey {
  _UnnamedPicture(Uint8List bytes)
    : _bytes = WeakReference(bytes),
      hashCode = identityHashCode(bytes);

  final WeakReference<Uint8List> _bytes;

  @override
  final int hashCode;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! _UnnamedPicture) return false;
    final bytes = _bytes.target;
    return bytes != null && identical(bytes, other._bytes.target);
  }
}

/// Decodes one file and tells the picture cache what an animation really costs.
///
/// An animation keeps its whole file for as long as it can play, which the
/// framework leaves out of its count.
class PictureCompleter extends MultiFrameImageStreamCompleter {
  PictureCompleter({
    required Future<ui.Codec> codec,
    required int fileBytes,
    super.debugLabel,
  }) : super(codec: codec, scale: 1) {
    unawaited(
      codec.then(
        (ready) => _fileBytes = ready.frameCount > 1 ? fileBytes : 0,
        // The framework reports it.
        onError: (Object _) => 0,
      ),
    );
  }

  int _fileBytes = 0;
  int _held = 0;

  /// Where the picture cache keeps this; set by the outermost provider.
  Object? cacheKey;

  /// What this holds while it can play; 0 for a still.
  int get heldBytes => _held;

  @override
  void setImage(ImageInfo image) {
    if (_fileBytes == 0) return super.setImage(image);
    final counted = _AnimationFrame(image.image.clone(), _fileBytes, image);
    image.dispose();
    _held = counted.sizeBytes;
    offScreenAnimations._plays(this);
    super.setImage(counted);
  }

  @override
  void addListener(ImageStreamListener listener) {
    offScreenAnimations._returned(this);
    super.addListener(listener);
  }

  @override
  void removeListener(ImageStreamListener listener) {
    super.removeListener(listener);
    if (!hasListeners && _held > 0) offScreenAnimations._left(this);
  }

  @override
  void onDisposed() {
    offScreenAnimations._gone(this);
    super.onDisposed();
  }
}

/// A frame that weighs its pixels, the frame before it and the file.
class _AnimationFrame extends ImageInfo {
  _AnimationFrame(ui.Image image, this.fileBytes, ImageInfo from)
    : super(image: image, scale: from.scale, debugLabel: from.debugLabel);

  final int fileBytes;

  @override
  int get sizeBytes => super.sizeBytes * 2 + fileBytes;

  @override
  ImageInfo clone() => _AnimationFrame(image.clone(), fileBytes, this);
}

/// Lets animations nobody looks at go, the longest unseen first, once they
/// weigh more than a [_share] of the picture cache.
///
/// Their first frame stays cached as a still and their file on disk, so one
/// that comes back shows at once and starts moving a moment later.
///
/// Unseen includes paused: a widget behind a sheet or in an unfocused window
/// holds its animation without listening to it. The cache then loses only its
/// own copy, and [_putBack] returns the held one, so nothing starts again.
class OffScreenAnimations {
  static const _share = 6;

  final _unseen = <PictureCompleter>{};

  /// Every animation still held by anybody, by where the picture cache keeps it.
  final _playable = <Object, PictureCompleter>{};
  int _heldBytes = 0;

  @visibleForTesting
  int get heldBytes => _heldBytes;

  void _left(PictureCompleter animation) {
    if (animation.cacheKey == null || !_unseen.add(animation)) return;
    _heldBytes += animation.heldBytes;
    final cache = PaintingBinding.instance.imageCache;
    while (_heldBytes > cache.maximumSizeBytes ~/ _share) {
      final oldest = _unseen.first;
      _returned(oldest);
      cache.evict(oldest.cacheKey!, includeLive: false);
    }
  }

  void _returned(PictureCompleter animation) {
    if (_unseen.remove(animation)) _heldBytes -= animation.heldBytes;
  }

  void _plays(PictureCompleter animation) {
    final key = animation.cacheKey;
    if (key != null) _playable[key] = animation;
  }

  void _gone(PictureCompleter animation) {
    _returned(animation);
    final key = animation.cacheKey;
    if (identical(_playable[key], animation)) _playable.remove(key);
  }

  void _putBack(Object key) {
    final held = _playable[key];
    final cache = PaintingBinding.instance.imageCache;
    if (held == null || !cache.statusForKey(key).untracked) return;
    // The cache drops a picture nobody listens to, and the caller only does after this.
    final untilThen = ImageStreamListener((info, _) => info.dispose());
    held.addListener(untilThen);
    cache.putIfAbsent(key, () => held);
    scheduleMicrotask(() => held.removeListener(untilThen));
  }
}

final offScreenAnimations = OffScreenAnimations();

/// A picture that goes on where it was when it is resolved again by a widget
/// that only paused it, whatever the picture cache let go in between.
mixin ResumedPicture<T extends Object> on ImageProvider<T> {
  @override
  void resolveStreamForKey(
    ImageConfiguration configuration,
    ImageStream stream,
    T key,
    ImageErrorListener handleError,
  ) {
    offScreenAnimations._putBack(key);
    super.resolveStreamForKey(configuration, stream, key, handleError);
  }
}
