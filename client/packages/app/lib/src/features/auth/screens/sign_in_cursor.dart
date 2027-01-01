// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where the cursor goes when the sign-in form turns into another one.
library;

import 'package:flutter/widgets.dart';

import 'sign_in_form_parts.dart';

class SignInCursor {
  SignInCursor(this._wide);

  /// Whether the window has room for a cursor nobody asked a keyboard for.
  final bool Function() _wide;

  final username = FocusNode();
  final password = FocusNode();

  /// The top of the form, brought back into view when it turns into another one.
  final top = GlobalKey();

  /// The create step opened and emptied the password, which is what comes next.
  void toEmptiedPassword() {
    showFromTop(top);
    if (_wide()) password.requestFocus();
  }

  /// After the way on's button, which vanishes under the finger that pressed it.
  void afterWayOn({required bool nameNeeded}) {
    if (nameNeeded) {
      username.requestFocus();
    } else if (_wide()) {
      password.requestFocus();
    }
  }

  void dispose() {
    username.dispose();
    password.dispose();
  }
}
