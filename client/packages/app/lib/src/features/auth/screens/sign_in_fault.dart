// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The sign-in form's current failure and the field it belongs to.
library;

import '../widgets/sign_in_error.dart';

/// Callers make changes inside the screen's `setState`; see [signInErrorFor].
class SignInFault {
  ({SignInErrorField field, String message, bool fromSignIn})? _current;

  SignInErrorField? get field => _current?.field;

  /// A sign-in's own error is marked, so a choice past it signs in.
  bool get fromSignIn => _current?.fromSignIn ?? false;

  void show((SignInErrorField, String)? error, {bool fromSignIn = false}) =>
      _current = error == null
      ? null
      : (field: error.$1, message: error.$2, fromSignIn: fromSignIn);

  void clear() => _current = null;

  /// A wrong username/password pair lands on the password, as does its own error.
  String? on(SignInErrorField field) =>
      _current?.field == field ||
          (field == SignInErrorField.password &&
              _current?.field == SignInErrorField.credentials)
      ? _current!.message
      : null;
}
