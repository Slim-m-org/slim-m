# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A file the server rewrites under the same name never strands a snapshot that recorded the old bytes.

A sealed attachment deleted and uploaded again, or healed, is sealed with a new salt under the
same keyed name: its name stays and its ciphertext changes. A backup used to replace the one
mirror copy, so every older snapshot then failed its drill and could not be restored.
"""
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import backup_fixtures as fixtures  # noqa: E402
from backup_deployment import Deployment, stored_name  # noqa: E402

PLAIN = b"the bytes a member uploaded"
SHA = fixtures.sha256_of(PLAIN)


class VersionsTestCase(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.live = Deployment(self.root, attachments=[(SHA, len(PLAIN), "image/png")])

    def assert_ok(self, result):
        code, out = result[:2]
        self.assertEqual(code, 0, out)

    def assert_restores(self, snapshot, *files):
        """Restores `snapshot` and checks each (expected bytes, name) under attachments/."""
        data_dir = self.root / f"restored-{snapshot.stem}"
        self.assert_ok(self.live.restore(snapshot, data_dir))
        for expected, name in zip(files[::2], files[1::2]):
            self.assertEqual((data_dir / "media" / "attachments" / name).read_bytes(), expected)


class ResealedAttachmentTest(VersionsTestCase):
    """D6: delete a file's only message, the GC removes it, and the same bytes are uploaded again."""

    def test_every_snapshot_drills_and_restores_the_ciphertext_it_recorded(self):
        first = fixtures.sealed_bytes("first salt", 200)
        name = self.live.seal(SHA, "", "attachment", first)
        _, _, older = self.live.back_up()
        second = fixtures.sealed_bytes("second salt", 200)
        self.live.seal(SHA, "", "attachment", second)

        code, out, newer = self.live.back_up()

        self.assertEqual(code, 0, out)
        self.assert_ok(self.live.drill(older))
        self.assert_ok(self.live.drill(newer))
        self.assert_restores(older, first, name)
        self.assert_restores(newer, second, name)

    def test_the_older_copy_survives_a_prune_while_a_snapshot_still_records_it(self):
        first = fixtures.sealed_bytes("first salt", 200)
        self.live.seal(SHA, "", "attachment", first)
        _, _, older = self.live.back_up()
        self.live.seal(SHA, "", "attachment", fixtures.sealed_bytes("second salt", 200))

        self.assert_ok(self.live.back_up("--prune-mirror"))

        self.assert_ok(self.live.drill(older))

    def test_an_older_copy_no_snapshot_records_is_pruned(self):
        self.live.seal(SHA, "", "attachment", fixtures.sealed_bytes("first salt", 200))
        _, _, older = self.live.back_up()
        self.live.seal(SHA, "", "attachment", fixtures.sealed_bytes("second salt", 200))
        self.live.back_up()
        older.unlink()

        self.assert_ok(self.live.back_up("--prune-mirror"))

        self.assertEqual(list((self.live.backup_root / "versions").iterdir()), [])

    def test_every_run_prunes_versions_but_keeps_mirror_files_without_the_flag(self):
        """E24: each rewrite added a version, and the nightly had no way to prune any."""
        self.live.seal(SHA, "", "attachment", fixtures.sealed_bytes("first salt", 200))
        _, _, older = self.live.back_up()
        for salt in ("second salt", "third salt"):
            self.live.seal(SHA, "", "attachment", fixtures.sealed_bytes(salt, 200))
            self.live.back_up()
        stray = self.live.backup_root / "attachments" / ("0" * 64)
        stray.write_bytes(b"a file a deleted message left")
        versions = self.live.backup_root / "versions"
        self.assertEqual(len(list(versions.iterdir())), 2)

        older.unlink()
        self.assert_ok(self.live.back_up())

        self.assertEqual(len(list(versions.iterdir())), 1, "only the version a retained snapshot records")
        self.assertTrue(stray.exists(), "the mirror itself is pruned only with --prune-mirror")


class HealedOriginalTest(VersionsTestCase):
    """D7: a damaged kept original healed by a new upload has the same size and new ciphertext."""

    def setUp(self):
        super().setUp()
        self.live.execute("UPDATE attachments SET original_size = 300")
        self.live.seal(SHA, "", "attachment", fixtures.sealed_bytes("attachment", 200))

    def test_a_healed_original_reaches_the_mirror_and_the_older_snapshot_keeps_its_own(self):
        damaged = fixtures.sealed_bytes("original before the heal", 300)
        name = self.live.seal(SHA, ".orig", "original", damaged)
        _, _, older = self.live.back_up()
        healed = fixtures.sealed_bytes("original after the heal", 300)
        self.live.seal(SHA, ".orig", "original", healed)

        code, out, newer = self.live.back_up()

        self.assertEqual(code, 0, out)
        self.assert_ok(self.live.drill(newer))
        self.assert_ok(self.live.drill(older))
        self.assert_restores(newer, healed, name)
        self.assert_restores(older, damaged, name)

    def test_an_original_that_does_not_match_its_row_is_reported_and_not_mirrored(self):
        recorded = fixtures.sealed_bytes("original", 300)
        name = self.live.seal(SHA, ".orig", "original", recorded)
        flipped = bytearray(recorded)
        flipped[100] ^= 1
        (self.live.media / "attachments" / name).write_bytes(bytes(flipped))

        code, out, _ = self.live.back_up()

        self.assertEqual(code, 3, out)
        self.assertIn(f"DOES NOT MATCH THE SNAPSHOT  attachments/{name}", out)
        self.assertFalse((self.live.backup_root / "attachments" / name).exists())


class SetAsideAttachmentTest(VersionsTestCase):
    """D2: after an ALLOW_NEW key change an attachment's only sealed copy is set aside."""

    def setUp(self):
        super().setUp()
        self.old = fixtures.sealed_bytes("sealed under the old key")
        self.name = stored_name("old key")
        (self.live.media / "attachments" / self.name).write_bytes(self.old)
        self.live.execute(
            "INSERT INTO lost_sealed_blobs (stored_name, sha256, suffix, stored_size, stored_sha256, "
            "lost_at) VALUES (?, ?, '', ?, ?, 1)", self.name, SHA, len(self.old),
            fixtures.sha256_of(self.old))

    def test_an_attachment_whose_only_copy_was_set_aside_is_not_missing(self):
        code, out, snapshot = self.live.back_up()

        self.assertEqual(code, 0, out)
        self.assert_ok(self.live.drill(snapshot))
        self.assert_restores(snapshot, self.old, self.name)

    def test_a_plain_twin_the_server_still_reads_is_mirrored_and_restored_too(self):
        fixtures.write_attachment_file(self.live.media, SHA, PLAIN)

        code, out, snapshot = self.live.back_up()

        self.assertEqual(code, 0, out)
        self.assert_ok(self.live.drill(snapshot))
        self.assert_restores(snapshot, PLAIN, SHA.hex(), self.old, self.name)


if __name__ == "__main__":
    unittest.main()
