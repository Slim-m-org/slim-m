# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Which files count as migrations, and the sha384 sqlx validates each by.

One definition shared by the lockfile writer, the immutability test and the
version check, so they cannot disagree on what a migration is.
"""
import hashlib
import pathlib
import re

NAME = re.compile(r"^(\d+)_.*\.sql$")
_NOT_CODE = re.compile(r"""--[^\n]*|/\*.*?(?:\*/|\Z)|'(?:[^']|'')*'|"(?:[^"]|"")*"|\[[^\]]*\]|`[^`]*`""", re.S)
# `AS (` opens a query in a view, a table or a CTE, and an expression only in a generated column.
_GENERATED = re.compile(
    r"\bGENERATED\s+ALWAYS\b|\bAS\s*\((?!\s*(?:SELECT|VALUES|WITH|INSERT|UPDATE|DELETE)\b)", re.I
)


def version_of(name: str) -> int | None:
    match = NAME.match(name)
    return int(match.group(1)) if match else None


def migration_files(directory: pathlib.Path) -> list[tuple[str, str]]:
    """`(file name, sha384 hex digest)` for every migration, sorted by name."""
    return [
        (path.name, hashlib.sha384(path.read_bytes()).hexdigest())
        for path in sorted(directory.glob("*.sql"))
        if NAME.match(path.name)
    ]


def generated_columns(sql: str) -> list[int]:
    """The line numbers where [sql] declares a generated column, comments and quoted text aside."""
    code = _NOT_CODE.sub(lambda found: re.sub(r"[^\n]", " ", found.group()), sql)
    return sorted({code.count("\n", 0, at.start()) + 1 for at in _GENERATED.finditer(code)})
