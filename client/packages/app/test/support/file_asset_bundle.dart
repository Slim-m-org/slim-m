// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The app's bundled files read straight from the package, so a load finishes
/// inside a pump; [without] leaves some out and [loaded] tells which were read.
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class FileAssetBundle extends CachingAssetBundle {
  FileAssetBundle({this.without = const {}});

  final Set<String> without;
  final loaded = <String>[];

  @override
  Future<ByteData> load(String key) async {
    loaded.add(key);
    final file = File(key);
    if (without.contains(key) || !file.existsSync()) {
      throw FlutterError('No asset $key.');
    }
    return ByteData.sublistView(file.readAsBytesSync());
  }
}
