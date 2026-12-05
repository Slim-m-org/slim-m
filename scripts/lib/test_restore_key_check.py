# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""What a restore does with the key check's answer: it reports the check's own words, tries sealed
pictures from the mirror, lets --skip-key-check past any refusal, and refuses a key file it cannot
read before it writes anything."""
import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))

import restore_key  # noqa: E402
import restore_lib  # noqa: E402
from test_restore_key import Completed, SealedSnapshotTestCase  # noqa: E402

REFUSED = "Error: the key in /restore/key does not open the sealed rows in /restore/db/x.db"
PICTURE = ("INSERT INTO profile_files VALUES (?, ?, 56, zeroblob(32))",
           "space-icon", "space-icon.sealed")


def docker(runner):
    return (mock.patch.object(restore_key.subprocess, "run", runner),
            mock.patch.object(restore_key, "_which", return_value="/usr/bin/docker"))


class KeyCheckAnswerTest(SealedSnapshotTestCase):
    def _restore_checked(self, runner, *extra):
        run, which = docker(runner)
        with run, which:
            return self._restore("--data-key-file", str(self._key()), *extra)

    def test_skip_key_check_restores_a_key_the_docker_check_refused_with_a_warning(self):
        self._setup()
        runner = mock.Mock(return_value=Completed(1, REFUSED))

        code, output = self._restore_checked(runner, "--skip-key-check")

        self.assertEqual(code, 0, output)
        runner.assert_called_once()
        self.assertIn("warning", output)
        self.assertIn(REFUSED, output)
        self.assertTrue((self.data_dir / "slimm.db").is_file())

    def test_skip_key_check_also_covers_a_check_that_could_not_run(self):
        self._setup()
        runner = mock.Mock(return_value=Completed(125, "docker: image not found"))

        code, output = self._restore_checked(runner, "--skip-key-check")

        self.assertEqual(code, 0, output)
        self.assertIn("image not found", output)

    def test_a_refusal_names_what_the_key_cannot_open_and_skip_key_check(self):
        self._setup()
        runner = mock.Mock(return_value=Completed(1, f"{REFUSED}: not the module secrets"))

        code, output = self._restore_checked(runner)

        self.assertEqual(code, 1)
        self.assertIn("module secrets", output)
        self.assertIn("--skip-key-check", output)
        self.assertFalse((self.data_dir / "slimm.db").exists())

    def test_the_note_is_what_the_check_said(self):
        self._setup()
        said = ("ok: SLIMM_DATA_KEY_ALLOW_NEW allowed this key on an earlier start, so the server "
                "starts on it, but it cannot open the module secrets in /restore/db/x.db")
        runner = mock.Mock(return_value=Completed(0, stdout=said + "\n"))

        code, output = self._restore_checked(runner)

        self.assertEqual(code, 0, output)
        self.assertIn(said, output)

    def test_a_check_that_found_nothing_to_open_is_not_reported_as_opening_rows(self):
        self._seal_only(*PICTURE)
        nothing = "ok: /restore/db/x.db holds no sealed rows, so there is nothing the key must open"
        runner = mock.Mock(return_value=Completed(0, stdout=nothing + "\n"))

        code, output = self._restore_checked(runner, "--allow-missing-files")

        self.assertEqual(code, 0, output)
        self.assertIn(nothing, output)
        self.assertNotIn("opens the sealed rows", output)

    def test_sealed_pictures_are_tried_from_the_mirror(self):
        self._seal_only(*PICTURE)
        runner = mock.Mock(return_value=Completed(0))

        self._restore_checked(runner, "--allow-missing-files")

        argv = runner.call_args.args[0]
        mirror = (self.backup_root / "avatars").resolve()
        self.assertIn(f"{mirror}:/restore/media/avatars:ro", argv)
        self.assertEqual(argv[argv.index("--media-dir") + 1], "/restore/media")

    def test_a_check_command_template_gets_the_mirror_as_media(self):
        self._seal_only(*PICTURE)
        runner = mock.Mock(return_value=Completed(0))

        with mock.patch.object(restore_key.subprocess, "run", runner):
            self._restore("--data-key-file", str(self._key()), "--allow-missing-files",
                          "--check-data-key-with", "check {db} {key} --media-dir {media}")

        self.assertEqual(runner.call_args.args[0][-1], str(self.backup_root.resolve()))

    def test_pictures_are_not_asked_about_when_none_is_sealed(self):
        self._setup()
        runner = mock.Mock(return_value=Completed(0))

        self._restore_checked(runner)

        self.assertNotIn("--media-dir", runner.call_args.args[0])


def unreadable(key):
    """os.access as this user would answer it if `key` were another user's 0400 file."""
    readable = restore_key.os.access

    def access(path, mode, *args, **kwargs):
        return Path(path) != key and readable(path, mode, *args, **kwargs)
    return mock.patch.object(restore_key.os, "access", access)


class KeyFileInputTest(SealedSnapshotTestCase):
    def test_an_unreadable_key_file_is_refused_before_anything_is_written(self):
        for sealed in (True, False):
            with self.subTest(sealed=sealed):
                self.setUp()
                self._setup(sealed=sealed)
                key = self._key()
                runner = mock.Mock(return_value=Completed(0))

                with mock.patch.object(restore_key.subprocess, "run", runner), unreadable(key):
                    code, output = self._restore("--data-key-file", str(key))

                self.assertEqual(code, 1, output)
                self.assertIn("cannot read", output)
                self.assertNotIn("Traceback", output)
                self.assertFalse((self.data_dir / "slimm.db").exists())

    def test_an_unreadable_key_file_stops_an_encrypted_restore_before_its_view_is_written(self):
        self._setup(sealed=False)
        key = self._key()

        with mock.patch.object(restore_lib.backup_age, "is_encrypted", return_value=True), \
                mock.patch.object(restore_lib.backup_age, "plain_view") as view, unreadable(key):
            code, output = self._restore("--data-key-file", str(key))

        self.assertEqual(code, 1, output)
        self.assertIn("cannot read", output)
        view.assert_not_called()
        self.assertFalse(self.data_dir.exists())

    def test_a_key_file_already_in_the_data_directory_is_replaced_whole(self):
        self._setup(sealed=False)
        self.data_dir.mkdir()
        held = self.data_dir / "slimm-data.key"
        held.write_text("an older key")
        held.chmod(0o400)

        code, output = self._restore("--force", "--data-key-file", str(self._key()))

        self.assertEqual(code, 0, output)
        self.assertEqual(held.read_text(), "c2VjcmV0")
        self.assertEqual(held.stat().st_mode & 0o777, 0o600)


if __name__ == "__main__":
    unittest.main()
