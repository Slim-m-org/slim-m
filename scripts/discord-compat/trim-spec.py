#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Trims Discord's published API description to what the contract test reads.

Usage: python3 -I trim-spec.py <openapi.json> <LICENSE> <out.json>

Take both inputs from github.com/discord/discord-api-spec (specs/openapi.json).
Kept: every operation a bot token may use, with its reply schemas, and the
schemas those reach. The licence travels inside the file.
"""

import json
import sys

METHODS = ("get", "put", "post", "patch", "delete")
WORDS_ONLY = ("description", "title", "examples", "example", "x-discord-union")


def references(node):
    if isinstance(node, dict):
        target = node.get("$ref")
        if isinstance(target, str):
            yield target.rsplit("/", 1)[1]
        for value in node.values():
            yield from references(value)
    elif isinstance(node, list):
        for value in node:
            yield from references(value)


def bare(node, is_map=False):
    """Drops prose; `is_map` marks an object whose keys are names, not keywords."""
    if isinstance(node, dict):
        return {
            key: bare(value, key in ("properties", "patternProperties"))
            for key, value in node.items()
            if is_map or key not in WORDS_ONLY
        }
    if isinstance(node, list):
        return [bare(value) for value in node]
    return node


def reply_schema(reply):
    media = reply.get("content", {}).get("application/json", {})
    return bare(media.get("schema")) if media else None


def is_for_bots(spec, operation):
    security = operation.get("security", spec.get("security", []))
    return any("BotToken" in scheme for scheme in security)


def bot_operations(spec):
    """Every operation a bot token may use, with the schema of each reply."""
    shared = spec["components"].get("responses", {})
    for path, item in sorted(spec["paths"].items()):
        for method in METHODS:
            operation = item.get(method)
            if operation is None or not is_for_bots(spec, operation):
                continue
            replies = {}
            for status, reply in operation["responses"].items():
                if "$ref" in reply:
                    reply = shared[reply["$ref"].rsplit("/", 1)[1]]
                replies[status] = reply_schema(reply)
            yield {"id": operation["operationId"], "method": method.upper(), "path": path, "replies": replies}


def reached_schemas(spec, operations):
    schemas, waiting = {}, list(references(operations))
    while waiting:
        name = waiting.pop()
        if name not in schemas:
            schemas[name] = bare(spec["components"]["schemas"][name])
            waiting.extend(references(schemas[name]))
    return schemas


def main(spec_path, licence_path, out_path):
    with open(spec_path, encoding="utf-8") as file:
        spec = json.load(file)
    operations = list(bot_operations(spec))
    schemas = reached_schemas(spec, operations)
    with open(licence_path, encoding="utf-8") as file:
        licence = file.read()
    out = {
        "source": "https://github.com/discord/discord-api-spec",
        "version": spec["info"]["version"],
        "license": licence,
        "operations": operations,
        "components": {"schemas": dict(sorted(schemas.items()))},
    }
    with open(out_path, "w", encoding="utf-8") as file:
        json.dump(out, file, separators=(",", ":"), ensure_ascii=True)
        file.write("\n")
    print(f"{len(operations)} operations, {len(schemas)} schemas")


if __name__ == "__main__":
    main(*sys.argv[1:4])
