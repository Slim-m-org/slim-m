# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""iOS and Android agree which calls are system calls: only a DM call is.

Dart sends `direct` with every `callStarted`. A voice channel is plain app audio, so neither
CallKit nor Telecom may hear of it; these read the three sources, since no Linux test can run
the native ones.
"""

import re
import unittest
from pathlib import Path

from test_ios_voip_invariant import body_of, scrub

CLIENT = Path(__file__).resolve().parents[2] / "client/packages"
SWIFT = CLIENT / "app/ios/Runner/VoiceCallReporter.swift"
KOTLIN = CLIENT / "platform/android/src/main/kotlin/top/npcserver/slimm/platform"
DART = CLIENT / "platform/lib/src"


def dart_code(path: Path) -> str:
    return "\n".join(line for line in path.read_text().splitlines() if not line.lstrip().startswith("//"))


class SystemCallParity(unittest.TestCase):
    def test_dart_names_a_dm_call_as_the_only_system_call(self):
        source = dart_code(DART / "call_presentation.dart")
        self.assertRegex(source, r"bool isSystemCall\(\{required bool direct\}\) => direct;")

    def test_dart_sends_direct_with_every_call_started(self):
        source = dart_code(DART / "call_lifecycle_channel.dart")
        self.assertRegex(source, r"invokeMethod<void>\('callStarted', \{[^}]*'direct': direct")

    def test_ios_requests_callkit_only_after_the_direct_check(self):
        body = body_of(scrub(SWIFT.read_text()), "func callStarted(id: UUID")
        self.assertIn("guard direct else", body)
        self.assertLess(body.index("guard direct else"), body.index("requestStart"))
        self.assertLess(body.index("guard direct else"), body.index("audio?.begin"))

    def test_ios_reads_direct_off_the_channel_call(self):
        body = body_of(scrub(SWIFT.read_text()), "private func handleCallStarted(")
        self.assertRegex(body, r"callStarted\(id: id, displayName: displayName, direct: args\[")
        raw = body_of(SWIFT.read_text(), "private func handleCallStarted(")
        self.assertIn('args["direct"] as? Bool', raw)

    def test_android_reports_to_telecom_only_for_a_direct_call(self):
        active = scrub((KOTLIN / "ActiveCall.kt").read_text())
        self.assertRegex(active, r"fun reportsToTelecom\(direct: Boolean\?\): Boolean = direct == true")
        body = body_of((KOTLIN / "CallLifecycleBridge.kt").read_text(), "channel.setMethodCallHandler")
        match = re.search(r'"callStarted" ->\s*if \(id != null && ActiveCall\.reportsToTelecom\(', body)
        self.assertIsNotNone(match, "callStarted must be gated on reportsToTelecom")


if __name__ == "__main__":
    unittest.main()
