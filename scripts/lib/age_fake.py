# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A stand-in `age` for the backup tests, which have no pip and may have no real binary.

It writes age's real header line, then the recipient and a digest of the plaintext, so a
wrong identity and a flipped byte both fail to decrypt the way age's authentication does.
"""
import hashlib
import stat
import sys
from pathlib import Path

SCRIPT = '''#!{python}
import base64, hashlib, sys
args = sys.argv[1:]
mode = args[0]
opts = dict(zip(args[1:-1:2], args[2:-1:2]))
src, out = args[-1], opts["-o"]
def lines(path, prefix):
    return [l.strip() for l in open(path) if l.startswith(prefix)]
data = open(src, "rb").read()
if mode == "--encrypt":
    recipient = lines(opts["-R"], "age1")[0]
    body = base64.b64encode(data).decode()
    digest = hashlib.sha256(data).hexdigest()
    open(out, "wb").write(f"age-encryption.org/v1\\n-> {{recipient}}\\n{{digest}}\\n{{body}}\\n".encode())
else:
    head, recipient, digest, body = data.decode().split("\\n")[:4]
    secret = lines(opts["-i"], "AGE-SECRET-KEY-")[0]
    if recipient != "-> age1" + secret.removeprefix("AGE-SECRET-KEY-"):
        sys.exit("age: error: no identity matched any of the recipients")
    plain = base64.b64decode(body)
    if hashlib.sha256(plain).hexdigest() != digest:
        sys.exit("age: error: payload authentication failed")
    open(out, "wb").write(plain)
'''


def install(directory):
    """Writes the fake binary into directory and returns its path."""
    path = Path(directory) / "age"
    path.write_text(SCRIPT.format(python=sys.executable))
    path.chmod(path.stat().st_mode | stat.S_IXUSR)
    return path


def key_pair(directory, name="main"):
    """A recipient file and the identity file that opens what it encrypts."""
    token = hashlib.sha256(name.encode()).hexdigest()[:20]
    recipients = Path(directory) / f"{name}-recipients.txt"
    identity = Path(directory) / f"{name}-identity.txt"
    recipients.write_text(f"# public\nage1{token}\n")
    identity.write_text(f"# created\nAGE-SECRET-KEY-{token}\n")
    return recipients, identity
