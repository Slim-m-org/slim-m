// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'package:flutter/widgets.dart';

/// Never built off the web; the screen picks the native view or the browser there.
class WebAppFrame extends StatelessWidget {
  const WebAppFrame({super.key, required this.url, this.onLoaded});

  final String url;
  final VoidCallback? onLoaded;

  @override
  Widget build(BuildContext context) =>
      throw UnsupportedError('the web app frame exists only on the web');
}
