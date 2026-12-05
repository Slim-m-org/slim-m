# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A backup with an age recipient file is written encrypted, drilled by digest and restored with the identity."""
import contextlib
import io
import json
import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))

import age_fake  # noqa: E402
import backup_age  # noqa: E402
import backup_fixtures as fixtures  # noqa: E402
import backup_lib  # noqa: E402
import backup_nightly  # noqa: E402
import restore_drill_lib  # noqa: E402
import restore_lib  # noqa: E402


def quiet(call, *args):
    out = io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
        return call(*args), out.getvalue()


class AgeBackupCase(unittest.TestCase):
    use_real_age = False

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.live, self.backup_root, self.data_dir = self.root / "live", self.root / "backup", self.root / "data"
        self.keys = self.root / "keys"
        self.keys.mkdir()
        if not self.use_real_age:
            patch = mock.patch.dict(os.environ, {"SLIMM_AGE_BIN": str(age_fake.install(self.keys))})
            patch.start()
            self.addCleanup(patch.stop)
        self.recipients, self.identity = self.keys / "recipients.txt", self.keys / "identity.txt"
        self._make_keys()
        self.photo = b"an attachment"
        self.sha = fixtures.sha256_of(self.photo)
        fixtures.build_database(self.live / "slimm.db", attachments=[(self.sha, len(self.photo), "image/png")])
        fixtures.write_attachment_file(self.live / "media", self.sha, self.photo)
        (self.live / "modules").mkdir()
        module = sqlite3.connect(str(self.live / "modules" / "notes.db"))
        module.execute("CREATE TABLE kv (k TEXT)")
        module.commit()
        module.close()

    def _make_keys(self):
        self.recipients, self.identity = self._key_pair("main")

    def _key_pair(self, name):
        return age_fake.key_pair(self.keys, name)

    def back_up(self, *extra, recipients=True):
        argv = ["--database-path", str(self.live / "slimm.db"), "--media-dir", str(self.live / "media"),
                "--backup-root", str(self.backup_root)]
        if recipients:
            argv += ["--age-recipients", str(self.recipients)]
        return quiet(backup_lib.take_backup, backup_lib.parse_args(argv + list(extra)))

    def _newest_snapshot(self):
        return backup_age.encrypted_snapshots(self.backup_root)[-1]


class PlainBranchTest(AgeBackupCase):
    def test_without_recipients_nothing_is_encrypted(self):
        (code, _), _ = self.back_up(recipients=False)

        self.assertEqual(code, 0)
        self.assertEqual(len(list((self.backup_root / "db").glob("slimm-*.db"))), 1)
        self.assertFalse(list(self.backup_root.rglob("*.age")))
        manifest = json.loads(next((self.backup_root / "db").glob("*.manifest.json")).read_text())
        self.assertIsNone(manifest["encryption"])

    def test_the_plain_nightly_drill_still_restores(self):
        self.back_up(recipients=False)
        code, out = quiet(restore_drill_lib.run, restore_drill_lib.parse_args(["--backup-root", str(self.backup_root)]))

        self.assertEqual(code, 0, out)


class AgeBranchTest(AgeBackupCase):
    def test_the_snapshot_and_module_files_are_ciphertext_with_a_recorded_digest(self):
        (code, _), _ = self.back_up()

        self.assertEqual(code, 0)
        self.assertFalse(list((self.backup_root / "db").glob("slimm-*.db")), "a plain snapshot was left behind")
        self.assertFalse((self.backup_root / "modules" / "notes.db").exists())
        for path in (self._newest_snapshot(), self.backup_root / "modules" / "notes.db.age"):
            self.assertTrue(path.read_bytes().startswith(backup_age.HEADER))
            self.assertIsNone(backup_age.problem_with(path))
        self.assertFalse((self.backup_root / backup_age.STAGING).exists(), "the plain staging copy was left behind")

    def test_the_manifest_records_the_ciphertext_digest(self):
        self.back_up()
        manifest = json.loads(Path(str(self._newest_snapshot()) + ".manifest.json").read_text())

        self.assertEqual(manifest["encryption"]["snapshot_sha256"], backup_age.recorded_digest(self._newest_snapshot()))
        self.assertEqual(manifest["encryption"]["modules"], ["notes.db"])

    def test_a_missing_recipient_file_fails_and_says_so(self):
        self.recipients.unlink()
        (code, _), out = self.back_up()

        self.assertEqual(code, backup_lib.EXIT_FAILED)
        self.assertIn("no age recipient file", out)
        self.assertFalse((self.backup_root / backup_age.STAGING).exists())

    def test_a_failing_age_binary_fails_the_backup_and_cleans_the_staging_copy(self):
        with mock.patch.dict(os.environ, {"SLIMM_AGE_BIN": "/nonexistent/age"}):
            (code, _), out = self.back_up()

        self.assertEqual(code, backup_lib.EXIT_FAILED)
        self.assertIn("encrypting the backup failed", out)
        self.assertFalse((self.backup_root / backup_age.STAGING).exists())

    def test_pruning_keeps_the_newest_and_removes_digests_and_manifests(self):
        for stamp in ("20260101T000000Z", "20260102T000000Z"):
            old = self.backup_root / "db" / f"slimm-{stamp}.db.age"
            old.parent.mkdir(parents=True, exist_ok=True)
            old.write_bytes(backup_age.HEADER)
            backup_age.digest_path(old).write_text("x")
            Path(str(old) + ".manifest.json").write_text("{}")
        self.back_up("--keep", "1")

        kept = sorted(path.name for path in (self.backup_root / "db").iterdir())
        self.assertEqual(len(kept), 4, kept)
        self.assertTrue(any(name.endswith(".files.json.gz") for name in kept), kept)

    def test_the_mirror_is_pruned_from_the_file_list_beside_each_encrypted_snapshot(self):
        stray = self.backup_root / "attachments" / ("0" * 64)
        stray.parent.mkdir(parents=True)
        stray.write_bytes(b"x")
        (code, warnings), _ = self.back_up("--prune-mirror")

        self.assertEqual(code, 0, warnings)
        self.assertFalse(stray.exists())
        self.assertTrue((self.backup_root / "attachments" / self.sha.hex()).exists())

    def test_an_encrypted_snapshot_without_a_file_list_stops_the_prune_and_says_why(self):
        self.back_up()
        older = self._newest_snapshot()
        Path(f"{older}.files.json.gz").unlink()
        older.rename(older.with_name("slimm-20000101T000000Z.db.age"))
        stray = self.backup_root / "versions" / ("0" * 64)
        stray.parent.mkdir(parents=True)
        stray.write_bytes(b"x")
        (code, warnings), _ = self.back_up()

        self.assertEqual(code, backup_lib.EXIT_WARNINGS)
        self.assertTrue(stray.exists())
        self.assertTrue(any("no file list" in warning for warning in warnings), warnings)

    def test_plain_snapshots_left_from_before_are_warned_about(self):
        self.back_up(recipients=False)
        (code, _), out = self.back_up()

        self.assertEqual(code, backup_lib.EXIT_WARNINGS)
        self.assertIn("plain snapshot", out)


class NightlyDrillTest(AgeBackupCase):
    def _nightly(self):
        args = backup_nightly.parse_args([
            "--database-path", str(self.live / "slimm.db"), "--media-dir", str(self.live / "media"),
            "--backup-root", str(self.backup_root), "--status-dir", str(self.root / "status"),
            "--age-recipients", str(self.recipients)])
        return quiet(backup_nightly.run_once, args)[0]

    def test_a_clean_run_is_verified_without_the_identity(self):
        self.identity.unlink()

        self.assertTrue(self._nightly()["ok"])

    def test_a_flipped_byte_is_caught_by_the_recorded_digest(self):
        self._nightly()
        target = self.backup_root / "modules" / "notes.db.age"
        data = bytearray(target.read_bytes())
        data[-3] ^= 1
        target.write_bytes(bytes(data))

        code, out = quiet(backup_age.drill, self.backup_root)

        self.assertEqual(code, 1)
        self.assertIn("does not match the digest recorded", out)

    def test_a_missing_digest_file_fails(self):
        self._nightly()
        backup_age.digest_path(self._newest_snapshot()).unlink()

        self.assertEqual(quiet(backup_age.drill, self.backup_root)[0], 1)

    def test_a_file_that_is_not_age_fails(self):
        self._nightly()
        self._newest_snapshot().write_bytes(b"SQLite format 3\x00 plain")

        code, out = quiet(backup_age.drill, self.backup_root)

        self.assertEqual(code, 1)
        self.assertIn("is not an age file", out)

    def test_no_encrypted_snapshot_fails(self):
        self.assertEqual(quiet(backup_age.drill, self.backup_root)[0], 1)

    def test_the_nightly_drill_reports_the_broken_file(self):
        self._nightly()
        self._newest_snapshot().write_bytes(b"junk")
        args = backup_nightly.parse_args([
            "--backup-root", str(self.backup_root), "--status-dir", str(self.root / "status"),
            "--age-recipients", str(self.recipients)])

        ok, error = backup_nightly._drill(args)

        self.assertFalse(ok)
        self.assertIn("is not an age file", error)


class ManualDrillAndRestoreTest(AgeBackupCase):
    def setUp(self):
        super().setUp()
        self.back_up()

    def _drill(self, *extra):
        return quiet(restore_drill_lib.run, restore_drill_lib.parse_args(["--backup-root", str(self.backup_root), *extra]))

    def _restore(self, *extra):
        return quiet(restore_lib.run, restore_lib.parse_args(
            ["--backup-root", str(self.backup_root), "--data-dir", str(self.data_dir), *extra]))

    def test_the_manual_drill_with_the_identity_restores_and_checks_everything(self):
        code, out = self._drill("--age-identity", str(self.identity))

        self.assertEqual(code, 0, out)
        self.assertIn("attachments: 1/1 verified", out)
        self.assertIn("modules: 1/1", out)
        self.assertFalse(list((self.backup_root / "restore-drill").rglob("*")), "plain scratch left behind")

    def test_the_manual_drill_without_the_identity_refuses(self):
        code, out = self._drill()

        self.assertEqual(code, 1)
        self.assertIn("--age-identity", out)

    def test_the_wrong_identity_fails_the_drill(self):
        _, other = self._key_pair("other")
        code, out = self._drill("--age-identity", str(other))

        self.assertEqual(code, 1)
        self.assertIn("age failed", out)

    def test_a_full_restore_with_the_identity_brings_back_the_database_and_files(self):
        code, out = self._restore("--age-identity", str(self.identity))

        self.assertEqual(code, 0, out)
        restored = sqlite3.connect(str(self.data_dir / "slimm.db"))
        self.assertEqual(restored.execute("SELECT count(*) FROM attachments").fetchone()[0], 1)
        restored.close()
        self.assertEqual((self.data_dir / "media" / "attachments" / self.sha.hex()).read_bytes(), self.photo)
        self.assertTrue((self.data_dir / "modules" / "notes.db").is_file())
        self.assertFalse([p for p in self.data_dir.iterdir() if p.name.startswith(".age-view-")])

    def test_a_restore_without_the_identity_writes_nothing(self):
        code, out = self._restore()

        self.assertEqual(code, 1)
        self.assertIn("nothing was restored", out)
        self.assertFalse((self.data_dir / "slimm.db").exists())

    def test_a_damaged_ciphertext_is_refused_before_anything_is_restored(self):
        data = bytearray(self._newest_snapshot().read_bytes())
        data[-3] ^= 1
        self._newest_snapshot().write_bytes(bytes(data))
        code, out = self._restore("--age-identity", str(self.identity))

        self.assertEqual(code, 1)
        self.assertFalse((self.data_dir / "slimm.db").exists())
        self.assertIn("digest recorded", out)

    def test_a_migration_limit_no_encrypted_snapshot_meets_restores_nothing(self):
        older = self._newest_snapshot().with_name("slimm-20200101T000000Z.db.age")
        shutil.copy(self._newest_snapshot(), older)
        backup_age.digest_path(older).write_text(backup_age.digest_path(self._newest_snapshot()).read_text())
        code, out = self._restore("--age-identity", str(self.identity), "--before-migration", "1")

        self.assertEqual(code, 1)
        self.assertIn("no snapshot", out)


class RealAge:
    use_real_age = True

    def _key_pair(self, name):
        identity = self.keys / f"{name}-real-identity.txt"
        recipients = self.keys / f"{name}-real-recipients.txt"
        subprocess.run(["age-keygen", "-o", str(identity)], check=True, capture_output=True)
        public = subprocess.run(["age-keygen", "-y", str(identity)], check=True, capture_output=True, text=True)
        recipients.write_text(public.stdout)
        return recipients, identity


NEEDS_AGE = unittest.skipUnless(shutil.which("age") and shutil.which("age-keygen"), "the real age binary is not installed")


@NEEDS_AGE
class RealAgeNightlyDrillTest(RealAge, NightlyDrillTest):
    pass


@NEEDS_AGE
class RealAgeRestoreTest(RealAge, ManualDrillAndRestoreTest):
    pass


if __name__ == "__main__":
    unittest.main()
