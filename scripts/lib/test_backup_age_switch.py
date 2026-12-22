# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The nightly verdict with encryption on, switching it off, and what a killed run leaves behind."""
import os
import shutil
import signal
import sys
import time
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))

import backup_age  # noqa: E402
import backup_fixtures as fixtures  # noqa: E402
import backup_nightly  # noqa: E402
import restore_drill_lib  # noqa: E402
import restore_lib  # noqa: E402
from test_backup_age import AgeBackupCase as AgeBackupTestCase, quiet  # noqa: E402

OLD_STAMP = "20200101T000000Z"


def _age_back_dated(case):
    """Moves the newest encrypted snapshot and its sidecars to an old stamp."""
    snapshot = case._newest_snapshot()
    prefix = snapshot.name
    for path in sorted(snapshot.parent.iterdir()):
        if path.name.startswith(prefix):
            path.rename(path.with_name(path.name.replace(snapshot.name[6:22], OLD_STAMP, 1)))


class NightlyVerdictTest(AgeBackupTestCase):
    def _nightly(self):
        args = backup_nightly.parse_args([
            "--database-path", str(self.live / "slimm.db"), "--media-dir", str(self.live / "media"),
            "--backup-root", str(self.backup_root), "--status-dir", str(self.root / "status"),
            "--age-recipients", str(self.recipients)])
        return quiet(backup_nightly.run_once, args)[0]

    def test_an_attachment_the_mirror_never_held_fails_the_drill(self):
        gone = fixtures.sha256_of(b"gone")
        fixtures.build_database(self.live / "slimm.db", attachments=[
            (self.sha, len(self.photo), "image/png"), (gone, 4, "text/plain")])

        status = self._nightly()

        self.assertFalse(status["ok"])
        self.assertEqual(status["stage"], "drill")
        self.assertIn(gone.hex(), status["error"])
        self.assertTrue(status["warnings"])
        self.assertTrue(backup_age.encrypted_snapshots(self.backup_root), "the snapshot is still kept")
        self.assertFalse((self.backup_root / backup_age.STAGING).exists())

    def test_a_snapshot_that_fails_its_integrity_check_fails_the_drill(self):
        with mock.patch.object(restore_drill_lib, "check_integrity", return_value="row 3 is damaged"):
            status = self._nightly()

        self.assertFalse(status["ok"])
        self.assertEqual(status["stage"], "drill")
        self.assertIn("integrity", status["error"])

    def test_an_unreadable_mirror_file_still_writes_the_snapshot_and_fails_the_drill(self):
        self._nightly()
        gone = self.live / "media"
        mirror_copy = next(p for p in (self.backup_root / "attachments").rglob("*") if p.is_file())
        shutil.rmtree(gone)
        mirror_copy.chmod(0)
        self.addCleanup(mirror_copy.chmod, 0o644)
        if os.access(mirror_copy, os.R_OK):
            self.skipTest("running as a user that ignores file modes")
        before = len(backup_age.encrypted_snapshots(self.backup_root))
        time.sleep(1.1)

        status = self._nightly()

        self.assertFalse(status["ok"])
        self.assertEqual(len(backup_age.encrypted_snapshots(self.backup_root)), before + 1)

    def test_an_unreadable_mirror_avatar_is_replaced_from_the_live_file(self):
        user = fixtures.new_user_id()
        fixtures.build_database(self.live / "slimm.db", attachments=[(self.sha, len(self.photo), "image/png")],
                                avatar_users=[(user, "ann")])
        fixtures.write_avatar_file(self.live / "media", user, b"avatar bytes")
        self.assertTrue(self._nightly()["ok"])
        mirror_copy = next(p for p in (self.backup_root / "avatars").rglob("*") if p.is_file())
        mirror_copy.chmod(0)
        self.addCleanup(mirror_copy.chmod, 0o644)
        if os.access(mirror_copy, os.R_OK):
            self.skipTest("running as a user that ignores file modes")
        before = len(backup_age.encrypted_snapshots(self.backup_root))
        time.sleep(1.1)

        status = self._nightly()

        self.assertEqual(len(backup_age.encrypted_snapshots(self.backup_root)), before + 1, status)
        self.assertTrue(status["ok"], status)
        self.assertEqual(mirror_copy.read_bytes(), b"avatar bytes")

    def test_a_clean_run_stays_verified(self):
        self.assertTrue(self._nightly()["ok"])


class SwitchingEncryptionOffTest(AgeBackupTestCase):
    def setUp(self):
        super().setUp()
        self.back_up()
        _age_back_dated(self)
        self.back_up(recipients=False)

    def test_the_plain_module_copy_replaces_the_encrypted_one(self):
        self.assertTrue((self.backup_root / "modules" / "notes.db").is_file())
        self.assertFalse((self.backup_root / "modules" / "notes.db.age").exists())
        self.assertFalse((self.backup_root / "modules" / "notes.db.age.sha256").exists())

    def test_the_drill_without_the_identity_judges_the_newest_plain_snapshot(self):
        code, out = quiet(restore_drill_lib.run,
                          restore_drill_lib.parse_args(["--backup-root", str(self.backup_root)]))

        self.assertEqual(code, 0, out)

    def test_a_restore_without_the_identity_restores_the_newest_plain_snapshot(self):
        code, out = quiet(restore_lib.run, restore_lib.parse_args(
            ["--backup-root", str(self.backup_root), "--data-dir", str(self.data_dir)]))

        self.assertEqual(code, 0, out)
        self.assertTrue((self.data_dir / "slimm.db").is_file())

    def test_an_older_encrypted_snapshot_is_not_what_a_restore_with_the_identity_picks(self):
        code, out = quiet(restore_lib.run, restore_lib.parse_args(
            ["--backup-root", str(self.backup_root), "--data-dir", str(self.data_dir),
             "--age-identity", str(self.identity)]))

        self.assertEqual(code, 0, out)
        plain = max(p.name for p in (self.backup_root / "db").glob("slimm-*.db"))
        self.assertIn(f"restored {plain}", out)


class SwitchingEncryptionOnTest(AgeBackupTestCase):
    def test_an_older_plain_snapshot_does_not_beat_the_newest_encrypted_one(self):
        self.back_up(recipients=False)
        plain = next((self.backup_root / "db").glob("slimm-*.db"))
        plain.rename(plain.with_name(f"slimm-{OLD_STAMP}.db"))
        self.back_up()

        code, out = quiet(restore_lib.run, restore_lib.parse_args(
            ["--backup-root", str(self.backup_root), "--data-dir", str(self.data_dir),
             "--age-identity", str(self.identity)]))

        self.assertEqual(code, 0, out)
        self.assertIn(f"restored {self._newest_snapshot().name.removesuffix('.age')}", out)

    def test_a_restore_that_needs_the_identity_still_refuses_without_it(self):
        self.back_up()

        code, out = quiet(restore_lib.run, restore_lib.parse_args(
            ["--backup-root", str(self.backup_root), "--data-dir", str(self.data_dir)]))

        self.assertEqual(code, 1)
        self.assertIn("nothing was restored", out)


class OlderPlainSnapshotAfterEncryptionTest(AgeBackupTestCase):
    def setUp(self):
        super().setUp()
        self.back_up(recipients=False)
        self.old = next((self.backup_root / "db").glob("slimm-*.db"))
        self.old = self.old.rename(self.old.with_name(f"slimm-{OLD_STAMP}.db"))
        self.back_up()

    def test_a_restore_of_that_snapshot_with_the_identity_brings_back_the_module_data(self):
        code, out = quiet(restore_lib.run, restore_lib.parse_args(
            ["--backup-root", str(self.backup_root), "--data-dir", str(self.data_dir),
             "--db-snapshot", str(self.old), "--age-identity", str(self.identity)]))

        self.assertEqual(code, 0, out)
        self.assertIn("module data files: 1 copied", out)

    def test_the_drill_of_that_snapshot_with_the_identity_passes(self):
        code, out = quiet(restore_drill_lib.run, restore_drill_lib.parse_args(
            ["--backup-root", str(self.backup_root), "--db-snapshot", str(self.old),
             "--age-identity", str(self.identity)]))

        self.assertEqual(code, 0, out)

    def test_without_the_identity_the_skipped_module_data_is_said(self):
        code, out = quiet(restore_lib.run, restore_lib.parse_args(
            ["--backup-root", str(self.backup_root), "--data-dir", str(self.data_dir),
             "--db-snapshot", str(self.old)]))

        self.assertIn("sealed module data files were skipped", out)


class KilledRunLeftoversTest(AgeBackupTestCase):
    def _make_old(self, path):
        old = time.time() - backup_age.STALE_SCRATCH_AGE_S - 60
        os.utime(path, (old, old))

    def test_a_staging_copy_a_killed_run_left_is_removed_by_the_next_run(self):
        left = self.backup_root / backup_age.STAGING / "20200101T000000Z"
        left.mkdir(parents=True)
        (left / "slimm-20200101T000000Z.db").write_bytes(b"plain database")
        self._make_old(left)

        self.back_up()

        self.assertFalse(left.exists())

    def test_a_fresh_staging_copy_may_belong_to_a_run_in_progress(self):
        other = self.backup_root / backup_age.STAGING / "20990101T000000Z"
        other.mkdir(parents=True)

        self.back_up()

        self.assertTrue(other.exists())

    def test_a_partial_ciphertext_and_a_decrypted_view_are_removed(self):
        partial = self.backup_root / "db" / ".slimm-20200101T000000Z.db.age.partial"
        view = self.backup_root / "restore-drill" / ".age-view-abc"
        partial.parent.mkdir(parents=True)
        partial.write_bytes(b"half")
        view.mkdir(parents=True)
        (view / "slimm.db").write_bytes(b"plain")
        self._make_old(partial)
        self._make_old(view)

        self.back_up()

        self.assertFalse(partial.exists())
        self.assertFalse(view.exists())

    def test_the_digest_is_on_disk_before_the_ciphertext_takes_its_name(self):
        seen = []
        real_replace = os.replace

        def replace(src, dst):
            if str(dst).endswith(backup_age.SUFFIX):
                seen.append(backup_age.digest_path(dst).is_file())
            return real_replace(src, dst)

        with mock.patch.object(backup_age.os, "replace", replace):
            self.back_up()

        self.assertTrue(seen and all(seen), seen)

    def test_a_terminate_signal_unwinds_so_the_finally_blocks_run(self):
        previous = signal.getsignal(signal.SIGTERM)
        self.addCleanup(signal.signal, signal.SIGTERM, previous)

        backup_nightly.exit_on_terminate()

        with self.assertRaises(SystemExit):
            signal.getsignal(signal.SIGTERM)(signal.SIGTERM, None)


if __name__ == "__main__":
    unittest.main()
