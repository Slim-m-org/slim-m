# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The iOS call Live Activity is wired end to end, read out of the project rather than grepped.

The activity only appears if the widget extension is a real target, is embedded and signed under its
own profile, the app declares NSSupportsLiveActivities, the app and the extension compile the same
attributes and intents, and a button press reaches the call controls Dart already listens on. There
is no Xcode here, so the project file is parsed and the pieces are compared with each other.
"""

import plistlib
import re
import unittest
from pathlib import Path

import pbxproj_parse as pbx

ROOT = Path(__file__).resolve().parents[2]
IOS = ROOT / "client/packages/app/ios"
EXT = IOS / "CallActivity"
TARGET = "CallActivity"
CONFIGS = ("Debug", "Release", "Profile")
SHARED = ("CallActivityAttributes.swift", "CallActivityIntents.swift")


def code(path: Path) -> str:
    text = re.sub(r"/\*.*?\*/", "", path.read_text(), flags=re.S)
    return re.sub(r"^[ \t]*//[^\n]*", "", text, flags=re.M)


class Project(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.project = pbx.parse((IOS / "Runner.xcodeproj/project.pbxproj").read_text())
        _, cls.target = pbx.target_named(cls.project, TARGET)
        _, cls.runner = pbx.target_named(cls.project, "Runner")
        _, cls.tests = pbx.target_named(cls.project, "RunnerTests")

    def test_every_id_a_target_names_is_defined(self):
        self.assertEqual(pbx.every_reference_resolves(self.project), set())

    def test_it_is_an_app_extension_listed_as_a_project_target(self):
        self.assertEqual(self.target["productType"], "com.apple.product-type.app-extension")
        root = self.project["objects"][self.project["rootObject"]]
        listed = [self.project["objects"][t]["name"] for t in root["targets"]]
        self.assertIn(TARGET, listed)

    def test_it_compiles_exactly_the_swift_files_in_its_folder(self):
        on_disk = sorted(p.name for p in EXT.glob("*.swift"))
        built = sorted(pbx.phase_files(self.project, self.target, "PBXSourcesBuildPhase"))
        self.assertEqual(built, on_disk)

    def test_the_app_embeds_it_and_depends_on_it(self):
        embedded = []
        for phase_id in self.runner["buildPhases"]:
            phase = self.project["objects"][phase_id]
            if phase["isa"] == "PBXCopyFilesBuildPhase" and phase["dstSubfolderSpec"] == "13":
                embedded += pbx.phase_files(self.project, {"buildPhases": [phase_id]}, "PBXCopyFilesBuildPhase")
        self.assertIn("CallActivity.appex", embedded)
        self.assertIn(TARGET, pbx.dependency_names(self.project, self.runner))

    def test_the_app_compiles_what_it_shares_with_the_extension(self):
        runner = pbx.phase_files(self.project, self.runner, "PBXSourcesBuildPhase")
        for name in (*SHARED, "CallLiveActivity.swift"):
            self.assertIn(name, runner)
        self.assertIn("CallLiveActivityTests.swift", pbx.phase_files(self.project, self.tests, "PBXSourcesBuildPhase"))

    def test_every_configuration_builds_under_a_bundle_id_inside_the_apps(self):
        settings = pbx.build_settings(self.project, self.target)
        self.assertEqual(set(settings), set(CONFIGS))
        app = pbx.build_settings(self.project, self.runner)["Release"]["PRODUCT_BUNDLE_IDENTIFIER"]
        for name, values in settings.items():
            self.assertEqual(values["PRODUCT_BUNDLE_IDENTIFIER"], f"{app}.{TARGET}", name)
            self.assertEqual(values["INFOPLIST_FILE"], f"{TARGET}/Info.plist", name)
            self.assertEqual(values["TARGETED_DEVICE_FAMILY"], "1", name)
            self.assertEqual(values["DEVELOPMENT_TEAM"], "76S78SUWVM", name)
            self.assertEqual(values["ALWAYS_EMBED_SWIFT_STANDARD_LIBRARIES"], "NO", name)

    def test_release_signs_manually_with_the_profile_the_export_names(self):
        release = pbx.build_settings(self.project, self.target)["Release"]
        self.assertEqual(release["CODE_SIGN_STYLE"], "Manual")
        export = plistlib.loads((IOS / "ExportOptions.plist").read_bytes())["provisioningProfiles"]
        self.assertEqual(export[release["PRODUCT_BUNDLE_IDENTIFIER"]], release["PROVISIONING_PROFILE_SPECIFIER"])


class Plists(unittest.TestCase):
    def test_it_is_a_widget_extension_with_the_apps_version_pair(self):
        info = plistlib.loads((EXT / "Info.plist").read_bytes())
        self.assertEqual(info["NSExtension"]["NSExtensionPointIdentifier"], "com.apple.widgetkit-extension")
        self.assertEqual(info["CFBundleShortVersionString"], "$(FLUTTER_BUILD_NAME)")
        self.assertEqual(info["CFBundleVersion"], "$(FLUTTER_BUILD_NUMBER)")

    def test_the_app_declares_live_activities(self):
        runner = plistlib.loads((IOS / "Runner/Info.plist").read_bytes())
        self.assertIs(runner["NSSupportsLiveActivities"], True)


class Handoff(unittest.TestCase):
    def test_button_words_are_the_ones_dart_reads(self):
        dart = (ROOT / "client/packages/platform/lib/src/call_presentation.dart").read_text()
        for action in re.findall(r"case (\w+)\s*=", code(EXT / "CallActivityAttributes.swift")):
            self.assertRegex(dart, rf"\b{action}\b", action)

    def test_the_reporter_forwards_the_activity_buttons_and_ends_it_with_the_call(self):
        reporter = code(IOS / "Runner/VoiceCallReporter.swift")
        self.assertIn("liveActivity.onControl", reporter)
        self.assertGreaterEqual(reporter.count("liveActivity.end()"), 2)
        self.assertIn("liveActivity.present(", reporter)

    def test_the_intents_run_in_the_app_process(self):
        self.assertEqual(len(re.findall(r":\s*LiveActivityIntent", code(EXT / "CallActivityIntents.swift"))), 2)


if __name__ == "__main__":
    unittest.main()
