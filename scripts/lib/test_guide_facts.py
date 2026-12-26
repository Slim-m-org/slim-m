# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Every command, name and number in the guide pages is one the shipped files have.

`deploy/site/host/`, `deploy/site/host/care/` and `deploy/site/move/` are copied from a terminal by somebody who cannot tell
a stale line from a wrong one. A command box must be pasted whole, so its commands are chained:
`docker compose run` reads whatever was pasted after it.
"""
import html
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def read(path: str) -> str:
    return (ROOT / path).read_text(encoding="utf-8")


def squeeze(text: str) -> str:
    return re.sub(r"\s+", " ", re.sub(r"\\\n", " ", text)).strip()


HOST = read("deploy/site/host/index.html") + read("deploy/site/host/care/index.html")
MOVE = read("deploy/site/move/index.html")
COMPOSE = read("docker-compose.yml") + read("docker-compose.voice.yml")
ENV = read("deploy/.env.example")
README = squeeze(read("deploy/README.md"))
DOCKERFILE = read("docker/server.Dockerfile")

IMAGE = "ghcr.io/slim-m-org/slim-m-server"
BACKUP = ("docker compose run --rm --no-deps backup python3 /scripts/backup.py "
          "--backup-root /backup --database-path /data/slimm.db --media-dir /data/media --modules-dir /data/modules")
KEY = 'SLIMM_DATA_KEY_FILE_HOST="$(pwd)/data-key.b64" docker compose run --rm restore'
# Commands the operator notes do not have word for word; what each one names is checked below.
OWN = {
    "sudo apt install -y git nano",
    "sudo dnf install -y git nano",
    "sudo apt update",
    "sudo apt install -y ca-certificates curl git nano",
    "sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc",
    "sudo curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc",
    ". /etc/os-release",
    'echo "deb [signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $VERSION_CODENAME stable" '
    "| sudo tee /etc/apt/sources.list.d/docker.list",
    'echo "deb [signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian $VERSION_CODENAME stable" '
    "| sudo tee /etc/apt/sources.list.d/docker.list",
    "sudo apt install -y docker-ce docker-compose-plugin",
    'su -c "apt update; apt install -y sudo; /usr/sbin/usermod -aG sudo $USER"',
    "sudo lvextend -r -l +100%FREE $(findmnt -no SOURCE /)",
    "sudo dnf config-manager addrepo --overwrite --from-repofile=https://download.docker.com/linux/fedora/docker-ce.repo",
    "sudo dnf install -y docker-ce docker-compose-plugin git nano",
    "sudo dnf install -y dnf-plugins-core git nano",
    "sudo dnf config-manager --add-repo https://download.docker.com/linux/alma/docker-ce.repo",
    "sudo dnf install -y docker-ce docker-compose-plugin",
    "sudo zypper --non-interactive install docker docker-compose git nano",
    "sudo pacman -Syu --noconfirm docker docker-compose git nano",
    "sudo systemctl enable --now docker",
    "sudo systemctl enable docker",
    "sudo reboot",
    "sudo usermod -aG docker $USER",
    "git clone https://github.com/Slim-m-org/slim-m.git",
    "cd slim-m",
    "cp deploy/.env.example .env",
    "nano .env",
    "git pull",
    "sudo mkdir -p /srv/slimm-backups",
    "chmod 600 data-key.b64",
    "sudo tar czf ~/slimm-backup.tar.gz -C /srv slimm-backups",
    "sudo tar xzf ~/slimm-backup.tar.gz -C /srv",
    "sudo chown $USER ~/slimm-backup.tar.gz",
    "docker compose ps",
    "docker compose down",
    "docker compose stop server",
    "docker compose up -d",
    "docker compose up -d --remove-orphans",
    "docker compose exec -T server slimm-server export-data-key > data-key.b64",
    f"{KEY} --force --data-key-file /key --skip-key-check",
    f"{KEY} --data-key-file /key --skip-key-check",
    "docker compose -f deploy/try.yml up -d",
    "docker compose -f deploy/try.yml down -v",
}
OWN_PATTERNS = (
    r"ssh root@203\.0\.113\.10",
    r"scp root@chat\.example\.com:(slimm-backup\.tar\.gz \.|slim-m/\.env slimm\.env|slim-m/data-key\.b64 \.)",
    r"scp (slimm-backup\.tar\.gz root@203\.0\.113\.20:|slimm\.env root@203\.0\.113\.20:slim-m/\.env"
    r"|data-key\.b64 root@203\.0\.113\.20:slim-m/)",
)


def boxes(page: str) -> list[str]:
    found = re.findall(r"<pre[^>]*><code>(.*?)</code></pre>", page, re.S)
    return [html.unescape(re.sub(r"<[^>]+>", "", box)).strip() for box in found]


def commands(box: str) -> tuple[list[str], list[str]]:
    """The commands of a box, and the lines of its heredoc."""
    body: list[str] = []
    heredoc = re.search(r"<<EOF\n(.*?)\nEOF$", box, re.S)
    if heredoc:
        body = heredoc.group(1).splitlines()
        box = box[: heredoc.start()].strip()
        box = re.sub(r" cat >> \.env$|^cat >> \.env$", "", box).removesuffix("&&")
    joined = re.sub(r"\\\n\s*", " ", box)
    return [squeeze(part) for part in re.split(r"&&|\n", joined) if part.strip()], body


def env_names(text: str) -> set[str]:
    return set(re.findall(r"^#? ?([A-Z][A-Z0-9_]+)=", text, re.M))


class GuideCommands(unittest.TestCase):
    def test_every_command_is_in_the_shipped_files(self) -> None:
        seen = 0
        for box in boxes(HOST):
            if re.fullmatch(r"([A-Z_]+=\S+\n?)+", box):
                self.assertLessEqual(env_names(box), env_names(ENV), box)
                continue
            found, body = commands(box)
            for command in found:
                seen += 1
                known = (command in OWN or command in README or command == BACKUP
                         or any(re.fullmatch(pattern, command) for pattern in OWN_PATTERNS))
                self.assertTrue(known, f"not in the shipped files: {command}")
            names = env_names("\n".join(body))
            self.assertLessEqual(names, env_names(ENV) | {"COMPOSE_FILE", "COMPOSE_PROFILES"}, box)
        self.assertGreater(seen, 30)

    def test_a_box_survives_being_pasted_whole(self) -> None:
        for box in boxes(HOST):
            if re.fullmatch(r"([A-Z_]+=\S+\n?)+", box):
                continue
            outside = re.sub(r"<<EOF\n.*?\nEOF$", "", box, flags=re.S)
            for line in outside.splitlines()[:-1]:
                self.assertRegex(line, r"(\\|&&)$", f"a pasted box would lose what follows: {line}")

    def test_the_proxy_leaves_user_at_host_alone(self) -> None:
        """Cloudflare rewrites anything like an address in a command unless the page switches that off."""
        for page in (HOST, MOVE):
            open_part = re.sub(r"<!--email_off-->.*?<!--/email_off-->", "", page, flags=re.S)
            self.assertEqual(re.findall(r"[\w.-]+@[\w.-]+", open_part), [])

    def test_what_the_commands_name_exists(self) -> None:
        self.assertTrue((ROOT / "deploy/try.yml").is_file())
        for service in ("server", "web", "caddy", "livekit", "backup", "restore"):
            self.assertRegex(COMPOSE, rf"(?m)^  {service}:$")
        for script in ("backup.py", "restore-drill.py"):
            self.assertIn("./scripts:/scripts:ro", COMPOSE)
            self.assertTrue((ROOT / "scripts" / script).is_file(), script)
        for flag in ("--force", "--skip-key-check", "--data-key-file"):
            self.assertIn(flag, read("scripts/lib/restore_lib.py"))
        self.assertIn("export-data-key", read("crates/slimm-server/src/main.rs"))
        self.assertIn(f"{IMAGE}:", COMPOSE)
        self.assertRegex(DOCKERFILE, r"SLIMM_PORT=8080")
        self.assertRegex(DOCKERFILE, r'VOLUME \["/data"\]')

    def test_the_ports_are_the_ones_opened(self) -> None:
        def setting(name: str) -> str:
            return re.search(rf"(?m)^#? ?{name}=([\d-]+)", ENV).group(1)

        cells = re.findall(r"<tr><t[dh][^>]*>(\d[^<]*)<", HOST)
        self.assertEqual(cells, [
            "80 TCP",
            "443 TCP and UDP",
            f"{setting('LIVEKIT_TCP_PORT')} TCP",
            f"{setting('LIVEKIT_TURN_UDP_PORT')} UDP",
            f"{setting('LIVEKIT_UDP_PORTS').replace('-', ' to ')} UDP",
        ])


class ServerFacts(unittest.TestCase):
    def test_the_disk_warning_is_the_rule_in_the_code(self) -> None:
        watch = read("crates/slimm-server/src/admin_alerts/watch.rs")
        size, share, floor = (int(re.search(pattern, watch).group(1)) for pattern in (
            r"LOW_DISK_BYTES: u64 = (\d+) \* GIB", r"LOW_DISK_SHARE_PERCENT: u64 = (\d+)", r"DEFAULT_MIN_DISK_FREE_MB: u64 = (\d+)"))
        self.assertIn(f"less than {share}% and less than {size} GB of the disk is free, or less than {floor // 1024} GB", HOST)

    def test_the_checksum_is_typed_where_the_app_asks_for_it(self) -> None:
        self.assertIn('type the checksum below the "Server alert"', HOST)
        alerts = "client/packages/app/lib/src/features/admin_alerts/widgets/"
        self.assertIn("'Server alert: '", read(alerts + "admin_alert_banner_host.dart"))
        self.assertIn("DataKeyConfirm()", read(alerts + "admin_alerts_card.dart"))

    def test_a_restore_with_the_key_names_the_flag_it_needs(self) -> None:
        keyed = [box for box in boxes(HOST) if "--data-key-file /key" in box]
        self.assertEqual(len(keyed), 2)
        for box in keyed:
            self.assertIn("--skip-key-check", box)


class ReadmeCommands(unittest.TestCase):
    def test_a_block_with_compose_run_survives_being_pasted_whole(self) -> None:
        blocks = re.findall(r"(?ms)^```bash\n(.*?)^```", read("deploy/README.md"))
        self.assertGreater(len(blocks), 5)
        for block in blocks:
            if not re.search(r"docker compose (run|exec)", block):
                continue
            for line in block.strip().splitlines()[:-1]:
                self.assertRegex(line, r"(\\|&&)$", f"a pasted block would lose what follows: {line}")

    def test_restore_says_what_a_sealed_database_needs(self) -> None:
        text = read("deploy/README.md")
        section = text[text.index("### Restoring a backup"):text.index("**When the backup lacks a file.**")]
        self.assertIn("--skip-key-check", section)
        keyed = re.findall(r"docker compose run --rm restore[^\n]*--data-key-file /key[^\n]*", text)
        self.assertTrue(keyed)
        for command in keyed:
            self.assertIn("--skip-key-check", command)


class MoveFacts(unittest.TestCase):
    def test_the_words_it_quotes_are_the_ones_on_screen(self) -> None:
        app = "".join(
            path.read_text(encoding="utf-8")
            for path in (ROOT / "client/packages/app/lib").rglob("*.dart")
        )
        for words in ("Move from Discord", "Space settings", "Open Discord", "Check the bot", "Bot token",
                      "Add the bot", "Start copying", "New code",
                      "This was me", "Connections", "For a bot written for Discord"):
            self.assertIn(words, MOVE)
            self.assertIn(words, app, words)
        reader = read("crates/slimm-discord-reader/src/command.rs")
        self.assertIn("Copy this server", reader)

    def test_the_numbers_are_the_ones_in_the_docs(self) -> None:
        mapping = squeeze(read("docs/discord-compat/mapping.md"))
        for number in ("5000", "4000", "64", "256"):
            self.assertIn(number, MOVE)
            self.assertIn(number, mapping.replace(",", ""))
        self.assertIn("at about 100 messages a second", MOVE)
        self.assertIn("at about 100 messages a second", squeeze(read("docs/discord-compat/guide.md")))
        self.assertIn("LASTS: Duration = Duration::from_secs(15 * 60)",
                      read("crates/slimm-server/src/discord/import/code.rs"))
        self.assertIn("RESTS_AT_MOST: i64 = 14 * DAY_MS",
                      read("crates/slimm-server/src/discord/import/expire.rs"))

    def test_the_pages_it_points_into_have_that_heading(self) -> None:
        links = re.findall(r'blob/main/([\w/.-]+\.md)(?:#([\w-]+))?"', HOST + MOVE)
        self.assertGreater(len(links), 2)
        for path, anchor in links:
            headings = re.findall(r"(?m)^#+ (.+)$", read(path))
            slugs = {re.sub(r"[^\w\s-]", "", h.lower()).replace(" ", "-") for h in headings}
            if anchor:
                self.assertIn(anchor, slugs, path)


if __name__ == "__main__":
    unittest.main()
