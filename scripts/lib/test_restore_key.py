# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A database with a sealed identity restores only with a key that opens it."""
import sqlite3
import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))

import restore_key  # noqa: E402
import restore_lib  # noqa: E402
from test_restore_lib import RestoreTestCase  # noqa: E402


class Completed:
    def __init__(self, code, stderr="", stdout=""):
        self.returncode, self.stderr, self.stdout = code, stderr, stdout


class SealedSnapshotTestCase(RestoreTestCase):
    """A backed-up snapshot made sealed, and a key file to restore it with."""

    def _seal_the_snapshot(self, sealed=True):
        snapshot = sorted((self.backup_root / "db").glob("*.db"))[-1]
        conn = sqlite3.connect(str(snapshot))
        conn.execute("INSERT INTO server_identity VALUES (1, zeroblob(32), zeroblob(32), 0, ?)",
                     ("enc1:abc" if sealed else None,))
        conn.commit()
        conn.close()
        return snapshot

    def _key(self):
        key = self.root / "key-copy"
        key.write_text("c2VjcmV0")
        return key

    def _setup(self, sealed=True):
        self._back_up()
        self._seal_the_snapshot(sealed)

    def _seal_only(self, sql, *parameters):
        """A snapshot whose identity seed is raw and whose one sealed value `sql` adds (D3)."""
        self._back_up()
        snapshot = self._seal_the_snapshot(sealed=False)
        conn = sqlite3.connect(str(snapshot))
        conn.execute(sql, parameters)
        conn.commit()
        conn.close()
        return snapshot


class SealedRestoreTest(SealedSnapshotTestCase):
    def test_a_sealed_database_is_refused_without_a_key_file(self):
        self._setup()

        code, output = self._restore()

        self.assertEqual(code, 1)
        self.assertIn("sealed", output)
        self.assertFalse((self.data_dir / "slimm.db").exists())

    def test_an_unsealed_identity_restores_without_a_key_as_before(self):
        self._setup(sealed=False)

        code, _ = self._restore()

        self.assertEqual(code, 0)

    def test_a_key_that_does_not_open_the_rows_restores_nothing(self):
        self._setup()
        runner = mock.Mock(return_value=Completed(1, "does not open"))

        with mock.patch.object(restore_key.subprocess, "run", runner), \
                mock.patch.object(restore_key, "_which", return_value="/usr/bin/docker"):
            code, output = self._restore("--data-key-file", str(self._key()))

        self.assertEqual(code, 1)
        self.assertIn("does not open", output)
        self.assertFalse((self.data_dir / "slimm.db").exists())

    def test_a_key_that_opens_the_rows_is_checked_by_the_server_image_and_placed(self):
        self._setup()
        runner = mock.Mock(return_value=Completed(0))

        with mock.patch.object(restore_key.subprocess, "run", runner), \
                mock.patch.object(restore_key, "_which", return_value="/usr/bin/docker"):
            code, _ = self._restore("--data-key-file", str(self._key()),
                                    "--server-image", "registry.example/server:1")

        self.assertEqual(code, 0)
        argv = runner.call_args.args[0]
        self.assertEqual(argv[0], "docker")
        self.assertIn("registry.example/server:1", argv)
        self.assertEqual(argv[argv.index("registry.example/server:1") + 1], "check-data-key")
        self.assertTrue((self.data_dir / "slimm-data.key").is_file())

    def test_a_deployment_that_keeps_the_key_in_a_variable_gets_no_key_file(self):
        self._setup()
        runner = mock.Mock(return_value=Completed(0))

        with mock.patch.object(restore_key.subprocess, "run", runner), \
                mock.patch.object(restore_key, "_which", return_value="/usr/bin/docker"):
            code, output = self._restore("--data-key-file", str(self._key()),
                                         "--key-in-environment")

        self.assertEqual(code, 0)
        self.assertFalse((self.data_dir / "slimm-data.key").exists())
        self.assertNotIn("no slimm-data.key was restored", output)
        runner.assert_called_once()

    def test_without_docker_the_check_is_named_for_the_operator_to_run(self):
        self._setup()

        with mock.patch.object(restore_key, "_which", return_value=None):
            code, output = self._restore("--data-key-file", str(self._key()))

        self.assertEqual(code, 1)
        self.assertIn("was not checked", output)
        self.assertIn("check-data-key", output)
        self.assertIn("--skip-key-check", output)
        self.assertFalse((self.data_dir / "slimm.db").exists())

    def test_skip_key_check_restores_a_sealed_database_nothing_could_check(self):
        self._setup()

        with mock.patch.object(restore_key, "_which", return_value=None):
            code, output = self._restore("--data-key-file", str(self._key()), "--skip-key-check")

        self.assertEqual(code, 0)
        self.assertIn("was not checked", output)
        self.assertTrue((self.data_dir / "slimm.db").is_file())

    def test_a_failed_check_that_is_not_a_wrong_key_is_not_called_one(self):
        self._setup()
        runner = mock.Mock(return_value=Completed(1, "Error: reading /restore/key: Permission denied"))

        with mock.patch.object(restore_key.subprocess, "run", runner), \
                mock.patch.object(restore_key, "_which", return_value="/usr/bin/docker"):
            code, output = self._restore("--data-key-file", str(self._key()))

        self.assertEqual(code, 1)
        self.assertIn("could not run", output)
        self.assertNotIn("does not open", output)

    def test_the_check_container_runs_as_the_key_files_owner(self):
        self._setup()
        runner = mock.Mock(return_value=Completed(0))
        key = self._key()

        with mock.patch.object(restore_key.subprocess, "run", runner), \
                mock.patch.object(restore_key, "_which", return_value="/usr/bin/docker"):
            self._restore("--data-key-file", str(key))

        argv = runner.call_args.args[0]
        info = key.stat()
        self.assertEqual(argv[argv.index("--user") + 1], f"{info.st_uid}:{info.st_gid}")

    def test_a_key_this_user_cannot_read_is_named_as_unreadable_not_wrong(self):
        self._setup()
        runner = mock.Mock(return_value=Completed(0))

        with mock.patch.object(restore_key.subprocess, "run", runner), \
                mock.patch.object(restore_key.os, "access", return_value=False):
            code, output = self._restore("--data-key-file", str(self._key()))

        self.assertEqual(code, 1)
        self.assertIn("cannot read", output)
        self.assertNotIn("does not open", output)
        runner.assert_not_called()

    def test_a_check_command_template_is_filled_in_and_run(self):
        self._setup()
        runner = mock.Mock(return_value=Completed(0))

        with mock.patch.object(restore_key.subprocess, "run", runner):
            code, _ = self._restore("--data-key-file", str(self._key()),
                                    "--check-data-key-with", "ssh box check {db} {key}")

        self.assertEqual(code, 0)
        argv = runner.call_args.args[0]
        self.assertEqual(argv[:3], ["ssh", "box", "check"])
        self.assertTrue(argv[3].endswith(".db") or "slimm" in argv[3])
        self.assertTrue(argv[4].endswith("key-copy"))

    def test_the_moved_aside_database_is_warned_about_after_a_sealed_restore(self):
        self._setup()
        self.data_dir.mkdir()
        (self.data_dir / "slimm.db").write_bytes(b"older database")
        runner = mock.Mock(return_value=Completed(0))

        with mock.patch.object(restore_key.subprocess, "run", runner), \
                mock.patch.object(restore_key, "_which", return_value="/usr/bin/docker"):
            code, output = self._restore("--force", "--data-key-file", str(self._key()))

        self.assertEqual(code, 0)
        self.assertIn("may hold the raw server identity seed", output)

    def test_sealed_attachments_are_checked_against_a_key_when_one_is_given(self):
        self._seal_only("INSERT INTO sealed_blobs VALUES (zeroblob(32), '', ?, 56, zeroblob(32))",
                        "0" * 64)
        runner = mock.Mock(return_value=Completed(0))
        with mock.patch.object(restore_key.subprocess, "run", runner), \
                mock.patch.object(restore_key, "_which", return_value="/usr/bin/docker"):
            code, output = self._restore("--data-key-file", str(self._key()))
        self.assertEqual(code, 0, output)
        runner.assert_called_once()

    def test_a_raw_seed_with_a_sealed_factor_restores_without_any_key(self):
        self._seal_only("INSERT INTO user_totp_factors (user_id, secret, created_at) "
                        "VALUES (?, 'enc1:abc', 0)", self.user)

        code, output = self._restore()

        self.assertEqual(code, 0, output)
        self.assertIn("no slimm-data.key was restored", output)

    def test_an_existing_key_in_the_data_dir_is_checked_and_kept_in_place(self):
        self._seal_only("INSERT INTO user_totp_factors (user_id, secret, created_at) "
                        "VALUES (?, 'enc1:abc', 0)", self.user)
        self.data_dir.mkdir()
        key = self.data_dir / "slimm-data.key"
        key.write_text("c2VjcmV0")
        runner = mock.Mock(return_value=Completed(0))

        with mock.patch.object(restore_key.subprocess, "run", runner), \
                mock.patch.object(restore_key, "_which", return_value="/usr/bin/docker"):
            code, output = self._restore("--data-key-file", str(key))
            again, output2 = self._restore("--force")

        self.assertEqual((code, again), (0, 0), output + output2)
        self.assertEqual(runner.call_count, 2)
        self.assertEqual(key.read_text(), "c2VjcmV0")

    def test_a_sealed_secret_or_picture_makes_the_database_sealed(self):
        sealed_values = {
            "two-factor": ("INSERT INTO user_totp_factors (user_id, secret, created_at) "
                           "VALUES (?, 'enc1:abc', 0)", self.user),
            "module": ("INSERT INTO module_settings VALUES (?, 'k', 'msec1:abc', 0)", "m"),
            "picture": ("INSERT INTO profile_files VALUES (?, 'space-icon.sealed', 56, zeroblob(32))",
                        "space-icon"),
        }
        for kind, (sql, parameter) in sealed_values.items():
            with self.subTest(kind=kind):
                self.setUp()
                self.assertTrue(restore_key.is_sealed(self._seal_only(sql, parameter)))

    def test_the_sealed_check_reads_a_database_without_the_column_as_unsealed(self):
        plain = self.root / "plain.db"
        conn = sqlite3.connect(str(plain))
        conn.execute("CREATE TABLE server_identity (id INTEGER PRIMARY KEY, secret_key BLOB)")
        conn.commit()
        conn.close()

        self.assertFalse(restore_key.is_sealed(plain))
        self.assertFalse(restore_key.is_sealed(self.root / "absent.db"))


if __name__ == "__main__":
    unittest.main()
