# Keys for end-to-end encrypted private messages: notes for later

Date: 2026-12-27.
Status: stopped. The owner chose voice and video only ([decision 0171](../decisions/0171-end-to-end-encrypted-calls.md)); nothing here was built or tested.
It adds to [e2ee-messages-2026-12.md](e2ee-messages-2026-12.md).

## What the owner had already answered

- The switch appears only when photos, voice messages and notifications work with it.
- Installed apps first, the browser later.
- An administrator may forbid it for a Space; allowed by default.
- History on a new device was not decided; "seamless like Discord" was the bar.

Discord is that seamless because its text is not end-to-end encrypted: the server simply sends the history again.

## The design as far as it got

- One random seed per person; signing and sealing keys come from it with HKDF-SHA-256 under separate labels.
- A signed list of devices that only grows. Each entry holds the hash of the one before and a number. Removing a device always makes a new seed, and the old one signs the new one.
- Everything that can open the seed is an entry in that list with a key of its own: devices, the recovery code, and the copy kept by Apple or Google. Otherwise a server could offer a false list at the moment of recovery.
- Approving a new device: both show a number after a commitment, and the old one picks it out of three; or a QR code that holds a secret.
- A short code typed by hand needs Argon2id, or it can be guessed offline.
- A new seed encrypts the one before, so that old messages stay readable.

## What it costs in taps

| Moment | Taps |
| --- | --- |
| First use | 0 |
| New phone, same platform, restored from the platform's copy | 0 |
| New phone with the old one at hand | About 3 |
| New phone, other platform, old one lost | Typing the recovery code |
| Everything lost and no code | Old messages are gone |

The rows with 0 taps trust the Apple or Google account instead of a second device.
That is the price of being seamless and has to be said on the screen.

## Traps found on the way

- `fresh_install.dart` wipes stored secrets on a first start, which would also wipe a restored copy.
- Android's Block Store documentation now points to Restore Credentials.
- An Apple keychain entry is only carried to other devices when it is marked as synchronisable.
- Ed25519 in the Dart package `cryptography` 2.9.0 takes a different path for different secret bits; use libsodium.
- The formal analysis of Keybase (IACR ePrint 2024/799) was not read; its page refused an automated download.
