# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Every host file or folder the self-host compose files mount carries the shared SELinux label.

Without it Fedora's own Docker, and any host with `selinux-enabled`, answers
"permission denied" for the Caddyfile, the scripts and the backup folder.
"""

import re
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from config_source import strip_comments  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
COMPOSE_FILES = ["docker-compose.yml", "docker-compose.voice.yml"]
HOST_MOUNT = re.compile(r"^\s+- ((?:\./|\$\{SLIMM_[A-Z_]+:-)\S+:/\S+)$", re.M)


def host_mounts(text: str) -> list[str]:
    return HOST_MOUNT.findall(strip_comments(text))


def options(mount: str) -> list[str]:
    last = mount.rsplit(":", 1)[1]
    return [] if last.startswith("/") else last.split(",")


class SelinuxLabelTest(unittest.TestCase):
    def test_every_host_mount_is_relabelled(self) -> None:
        for name in COMPOSE_FILES:
            mounts = host_mounts((ROOT / name).read_text())
            self.assertTrue(mounts, name)
            for mount in mounts:
                with self.subTest(file=name, mount=mount):
                    self.assertIn("z", options(mount))

    def test_a_mount_without_the_label_is_seen(self) -> None:
        for line in ("./scripts:/scripts:ro", "${SLIMM_BACKUP_DIR:-slimm_backups}:/backup"):
            found = host_mounts(f"    volumes:\n      - {line}\n")
            self.assertEqual(found, [line])
            self.assertNotIn("z", options(found[0]))

    def test_no_default_mount_is_a_device_of_the_host(self) -> None:
        """Relabelling /dev/null would change it for the whole computer."""
        for name in COMPOSE_FILES:
            self.assertNotIn("/dev/", " ".join(host_mounts((ROOT / name).read_text())), name)

    def test_the_stand_in_for_the_key_is_an_empty_file(self) -> None:
        self.assertIn("${SLIMM_DATA_KEY_FILE_HOST:-./deploy/no-key}:/key:ro,z", (ROOT / "docker-compose.yml").read_text())
        self.assertEqual((ROOT / "deploy/no-key").read_bytes(), b"")


if __name__ == "__main__":
    unittest.main()
