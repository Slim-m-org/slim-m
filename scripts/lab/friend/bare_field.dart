// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Flutter's own text field and nothing else, for mac_keys.py to compare with.
library;

import 'package:flutter/material.dart';

void main() => runApp(
  const MaterialApp(
    home: Scaffold(
      body: Center(
        child: SizedBox(
          width: 400,
          child: TextField(
            autocorrect: false,
            decoration: InputDecoration(border: OutlineInputBorder()),
          ),
        ),
      ),
    ),
  ),
);
