# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The list of slim-m's own bots, from slim-bots' bots/catalogue.json into the app's asset.

The app gets only what it shows or writes into a compose file: permissions as the server's bits, and
the settings a bot cannot start without. docs/bots/adding-a-bot.md describes what people do with it.
"""
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
ASSET = ROOT / "client/packages/app/assets/bots/catalogue.json"
PERMISSIONS = ROOT / "crates/slimm-server/src/permissions.rs"
MAX_WORDS = 12

_BIT = re.compile(r"pub const (\w+): Self = Self\(1 << (\d+)\);")
_VERSION = re.compile(r"\d+\.\d+(\.\d+)?")
_ID = re.compile(r"[a-z][a-z0-9]*(-[a-z0-9]+)*")
_SETTING = re.compile(r"[A-Z][A-Z0-9_]*")
# The app writes these two itself.
_OWN = ("SLIMM_URL", "SLIMM_BOT_TOKEN")
# The library reads channel ids from it for every bot, so it needs no "kind" to say so.
_CHANNELS = "SLIMM_CHANNELS"
# The setting of a service's address, and the one that lets it be plain http at home.
_ADDRESS, _HTTP = "_URL", "_ALLOW_HTTP"


def permission_bits() -> dict[str, int]:
    return {name: 1 << int(bit) for name, bit in _BIT.findall(PERMISSIONS.read_text(encoding="utf-8"))}


def _setting(source: dict, names: set[str]) -> dict:
    setting = {"name": source.get("name", ""), "label": source.get("label", "")}
    if source.get("example"):
        setting["example"] = source["example"]
    if source.get("secret"):
        setting["secret"] = True
    if source.get("kind") == "channel" or setting["name"] == _CHANNELS:
        setting["channel"] = True
    if setting["name"].endswith(_ADDRESS):
        setting["address"] = True
        allow_http = setting["name"].removesuffix(_ADDRESS) + _HTTP
        if allow_http in names:
            setting["allow_http"] = allow_http
    return setting


def _line_problems(where: str, text: object) -> list[str]:
    if not isinstance(text, str) or not text.strip():
        return [f"{where} is missing"]
    found = []
    if len(text.split()) > MAX_WORDS:
        found.append(f"{where} has more than {MAX_WORDS} words")
    if not text.isprintable() or "\u2014" in text:
        found.append(f"{where} is not one plain line")
    return found


def problems(asset: dict) -> list[str]:
    """Everything that keeps [asset] from working in the app, one line each."""
    found = [] if _VERSION.fullmatch(asset.get("version", "")) else ["version is not a number like 0.32"]
    every_bit = sum(permission_bits().values())
    seen = set()
    for bot in asset.get("bots", []):
        name = bot.get("id", "")
        if not _ID.fullmatch(name):
            found.append(f"{name!r}: id is not lower case letters, digits and dashes")
        if name in seen:
            found.append(f"{name}: listed twice")
        seen.add(name)
        for part in ("name", "summary", "next"):
            found += _line_problems(f"{name}: {part}", bot.get(part))
        if not isinstance(bot.get("permissions"), int) or bot["permissions"] & ~every_bit:
            found.append(f"{name}: permissions hold a bit the server does not have")
        for setting in bot.get("settings", []):
            key = setting.get("name", "")
            if not _SETTING.fullmatch(key) or key in _OWN:
                found.append(f"{name}: {key!r} cannot be a setting's name")
            found += _line_problems(f"{name}: label of {key}", setting.get("label"))
    return found


def for_app(source: dict, *, sample: bool = False) -> dict:
    """[source] as the app reads it; a ValueError names every problem at once."""
    bits = permission_bits()
    unknown = []
    bots = []
    for bot in source.get("bots", []):
        names = bot.get("permissions", [])
        offered = {s.get("name", "") for s in bot.get("settings", [])}
        unknown += [f"{bot.get('id')}: permissions name {p}, which the server does not have" for p in names if p not in bits]
        bots.append({
            **{part: bot.get(part, "") for part in ("id", "name", "summary", "next")},
            "permissions": sum(bits.get(p, 0) for p in set(names)),
            "settings": [_setting(s, offered) for s in bot.get("settings", []) if s.get("required")],
        })
    asset = {"version": source.get("version", ""), "bots": bots}
    if sample:
        asset["sample"] = True
    if wrong := unknown + problems(asset):
        raise ValueError("\n".join(wrong))
    return asset


def written(asset: dict) -> str:
    return json.dumps(asset, indent=2, ensure_ascii=False) + "\n"
