// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Flutter's own username and password fields, for mac_signup.py to compare with; LAB_FORM picks the variant.
library;

import 'dart:io';

import 'package:flutter/material.dart';

/// plain, group (an AutofillGroup with hints), obscured, or step (one field first, which the form then replaces).
final String kind = Platform.environment['LAB_FORM'] ?? 'plain';

void main() => runApp(const MaterialApp(home: Scaffold(body: SignUp())));

class SignUp extends StatefulWidget {
  const SignUp({super.key});

  @override
  State<SignUp> createState() => _SignUpState();
}

class _SignUpState extends State<SignUp> {
  bool first = kind == 'step';

  Widget field({bool obscured = false, String? hint}) => Padding(
    padding: const EdgeInsets.only(top: 16),
    child: TextField(
      autocorrect: false,
      obscureText: obscured,
      autofillHints: hint == null ? null : [hint],
      decoration: const InputDecoration(border: OutlineInputBorder()),
    ),
  );

  Widget column() {
    final group = kind == 'group';
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('Create your account'),
        const SizedBox(height: 24),
        if (first) ...[
          field(),
          TextButton(
            onPressed: () => setState(() => first = false),
            child: const Text('Continue'),
          ),
        ] else ...[
          field(hint: group ? AutofillHints.username : null),
          field(
            obscured: kind == 'obscured',
            hint: group ? AutofillHints.newPassword : null,
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Center(
    child: SizedBox(
      width: 400,
      child: kind == 'group'
          ? AutofillGroup(key: const ValueKey('group'), child: column())
          : column(),
    ),
  );
}
