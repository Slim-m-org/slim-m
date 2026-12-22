// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Reports the pixel size an [ImageProvider] resolves to.
library;

import 'package:flutter/widgets.dart';

/// Builds [builder] with the decoded size of [image], or null until it is known.
///
/// `current` is false while the size still belongs to an earlier image.
class ImageNaturalSize extends StatefulWidget {
  const ImageNaturalSize({
    super.key,
    required this.image,
    required this.builder,
  });

  final ImageProvider image;
  final Widget Function(BuildContext context, Size? size, bool current) builder;

  @override
  State<ImageNaturalSize> createState() => _ImageNaturalSizeState();
}

class _ImageNaturalSizeState extends State<ImageNaturalSize> {
  ImageStream? _stream;
  late final ImageStreamListener _listener = ImageStreamListener(
    _onImage,
    onError: (_, _) {},
  );
  Size? _size;
  Object? _sizeKey;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolve();
  }

  @override
  void didUpdateWidget(ImageNaturalSize old) {
    super.didUpdateWidget(old);
    if (old.image != widget.image) _resolve();
  }

  void _resolve() {
    final next = widget.image.resolve(createLocalImageConfiguration(context));
    if (next.key == _stream?.key) return;
    _stream?.removeListener(_listener);
    _stream = next;
    next.addListener(_listener);
  }

  void _onImage(ImageInfo info, bool synchronous) {
    final size = Size(
      info.image.width.toDouble(),
      info.image.height.toDouble(),
    );
    info.dispose();
    _stream?.removeListener(_listener);
    final key = _stream?.key;
    if (size == _size && key == _sizeKey) return;
    if (synchronous) {
      _size = size;
      _sizeKey = key;
    } else if (mounted) {
      setState(() {
        _size = size;
        _sizeKey = key;
      });
    }
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, _size, _size != null && _sizeKey == _stream?.key);
}
