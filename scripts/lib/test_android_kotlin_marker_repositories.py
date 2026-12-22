# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The kotlin.android plugin marker must come from Maven Central or its mirror, never the plugin portal.

The portal serves a different marker pom than the one verification-metadata.xml pins, so a build that
fell through to the portal failed verification. The kotlin.jvm marker is pinned at the portal's copy
(used by Flutter's own included build), so only the kotlin.android group may be carved out.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SETTINGS = ROOT / "client/packages/app/android/settings.gradle.kts"
MIRROR = ROOT / ".github/actions/gradle-mirror/maven-mirror.init.gradle.kts"
GROUP = "org.jetbrains.kotlin.android"


def scrub(source: str) -> str:
    """Gradle Kotlin DSL with comments removed; string literals are kept because the rules live in them."""
    source = re.sub(r"/\*.*?\*/", "", source, flags=re.S)
    return re.sub(r"(?m)^\s*//[^\n]*|(?<=\s)//[^\n]*", "", source)


def java_regex(literal: str) -> str:
    """The regex a Kotlin string literal denotes."""
    return literal.replace("\\\\", "\\")


class KotlinAndroidMarkerRepositories(unittest.TestCase):
    def test_the_plugin_portal_is_not_asked_for_the_kotlin_android_group(self):
        source = scrub(SETTINGS.read_text())
        portal = re.search(r"gradlePluginPortal\s*\{(.*?)\n\s{8}\}", source, flags=re.S)
        self.assertIsNotNone(portal, "gradlePluginPortal needs a content filter")
        self.assertIn(f'excludeGroup("{GROUP}")', portal.group(1))

    def test_the_portal_filter_leaves_other_kotlin_markers_alone(self):
        self.assertNotIn("excludeGroupByRegex", scrub(SETTINGS.read_text()))

    def test_the_mirror_serves_only_the_kotlin_android_marker(self):
        rule = re.search(r'excludeModuleByRegex\("((?:\\\\|[^"])*)",\s*"((?:\\\\|[^"])*)"\)', scrub(MIRROR.read_text()))
        self.assertIsNotNone(rule)
        group_re, module_re = (re.compile(java_regex(g)) for g in rule.groups())
        marker = "org.jetbrains.kotlin.android.gradle.plugin"
        self.assertTrue(module_re.fullmatch(marker))
        self.assertIsNone(group_re.fullmatch(GROUP), "the kotlin.android marker must not be excluded from the mirror")
        for group in ("org.jetbrains.kotlin.jvm", "org.jetbrains.kotlin.multiplatform", "com.google.gms.google-services", "org.jetbrains.kotlin"):
            self.assertTrue(group_re.fullmatch(group), f"{group} markers must stay off the mirror")


if __name__ == "__main__":
    unittest.main()
