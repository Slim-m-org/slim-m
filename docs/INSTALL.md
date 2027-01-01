<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# Installing slim-m

How to get the slim-m app on your device.
This page is for people joining someone's space, not for running a server - that is [deploy/README.md](../deploy/README.md).

You will need two things from whoever runs the space: its **address**, and usually an **invite code**.
Ask them for both before you start.

An invite link opened in a browser has a download button for the system you are on.
Without a link, open the space's address with `/get/windows`, `/get/macos`, `/get/linux` or `/get/android` on the end, for example `https://your-server-host/get/windows`.

## The short version

| You are on | Do this |
| --- | --- |
| Anything with a browser | Open the space's web address, if it has one. No install at all. |
| Fedora | `sudo dnf copr enable nc1107/slim-m` then `sudo dnf install slim-m-client` |
| Other Linux | `/get/linux`, then see [Other Linux](#other-linux) |
| Windows | `/get/windows`. If Windows warns, choose "More info" then "Run anyway". |
| macOS | `/get/macos` |
| Android | `/get/android`, or Google Play if you are invited to the test |
| iPhone or iPad | [The App Store](https://apps.apple.com/app/id6794496135) |

## The browser, which needs no install

A Space that runs the web client serves it at the `/app` path of its address, for example `https://your-server-host/app`.
The self-host setup runs it unless the operator switched it off.
Open the Space's address in a browser and choose "Open in web".
Nothing to download, nothing to update, and it works on a phone.

An invite link opened in a browser offers "Open in web" beside "Open in app" when the space serves the web client.
If the button is there, this is the easiest way in by a wide margin and you can stop reading here.

## Fedora

There is a package repository, which means updates arrive through `dnf` like anything else on the system:

```bash
sudo dnf copr enable nc1107/slim-m
sudo dnf install slim-m-client
```

This pulls in the tray-icon and screen-share dependencies for you and puts slim-m in the application launcher.
It is the best desktop experience and the one to prefer if you are on Fedora.
The COPR project follows `main`, so it also delivers builds that are not released yet.
A release is a build that has passed the release checks and has a what's new entry; the repository does not wait for one.

One oddity worth knowing: `dnf upgrade` can answer "Nothing to do" for up to 48 hours after a release, because dnf caches repository metadata that long.
`sudo dnf upgrade --refresh slim-m-client` skips the cache.

## Other Linux

`/get/linux` downloads the Flatpak bundle from the newest client release.
The tarball is on the [Releases](https://github.com/Slim-m-org/slim-m/releases) page: pick the newest release whose name starts with "client".

**Flatpak** (Ubuntu needs `sudo apt install flatpak` first):

```bash
flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
flatpak install ./slim-m-client-<version>.flatpak
flatpak run top.npcserver.slimm
```

The first line adds Flathub, where the runtime the app needs comes from.
There is no flatpak remote for slim-m yet, so `flatpak update` will not find new versions - you download the new bundle and install it over the old one.

**Tarball** (`-linux-amd64.tar.gz`): first install the libraries it needs.

On Ubuntu and Debian:

```bash
sudo apt install libmpv2 libayatana-appindicator3-1 libgstreamer-plugins-base1.0-0 libgles2
```

On Fedora:

```bash
sudo dnf install mpv-libs libayatana-appindicator-gtk3 libglvnd-gles
```

Then extract it and run `./slim-m` inside, or run `./install.sh` for a per-user install that updates itself (see [Updates](#updates-and-uninstalling)).
Screen share also needs `xdg-desktop-portal`.
It needs no keyring: your sign-in is kept in a file that only your own user account can read.
[packaging/linux/README.md](../packaging/linux/README.md) has the full dependency list.

## Windows

Download `slim-m-setup-<version>.exe` with `/get/windows` and run it.
That installs slim-m for your own account only, under `%LOCALAPPDATA%\slim-m`, adds a Start menu shortcut (and a desktop one if you tick it), registers an uninstaller in Apps & Features and asks for no administrator rights.
Run a newer setup over it to upgrade; the app also updates itself.

The other way is `slim-m-client-<version>-windows-x64.zip`: unzip it anywhere and double-click `install.cmd`, which lays out the same install.
Run the app from there, not from the unzipped folder: a copy run straight from the zip is never updated, though Settings > About offers to install it for automatic updates.
[packaging/windows/README.md](../packaging/windows/README.md) has the layout.

**Windows will try to stop you, and this is expected.**
There is no code-signing certificate for this project, so SmartScreen shows a blue box saying "Windows protected your PC" and "unrecognized app".
Its default button is **Don't run**, so you have to click **More info** first, then **Run anyway**.

That warning means Microsoft has not seen this app before, which is true.
If you would rather not click through it, use the browser instead.

On a server with no TURN over TLS, Windows Firewall may ask once, the first time a call does not connect over UDP straight away, whether slim-m may use public and private networks.
Either answer leaves calls working, because the call's own connection is outbound.
Updates keep running from the same place, so the question does not come back after an update.

## macOS

Download `slim-m-client-<version>-macos.zip` with `/get/macos` and unzip it.
If you still have an older `slimm_app.app`, put that one in the bin.

macOS asks once whether you want to open an app from the internet; choose **Open**.

Downloads older than 0.176 are not notarized by Apple, and macOS blocks them the first time.
To allow one of those:

1. Double-click the app once and close the warning.
2. Open System Settings, then Privacy & Security, and scroll down to the line about slim-m.
3. Click **Open Anyway**, and confirm with **Open** when the warning comes back.

On macOS 14 and older you can also right-click the app and choose **Open**.
Apple [removed that way](https://developer.apple.com/news/?id=saqachfa) in macOS 15.

If it still refuses, clear the quarantine flag directly:

```bash
xattr -d com.apple.quarantine /path/to/slim-m.app
```

You only have to do this once per download.

## Android

There are two ways to install, and they do not mix.

### Sideload the apk

Download `slim-m-client-android-arm64-v8a.apk` with `/get/android` and open it.
That is the one for nearly every phone.
`slim-m-client-android-armeabi-v7a.apk` is for old 32-bit phones and `slim-m-client-android-x86_64.apk` for emulators.
The app updates itself with the apk that matches its own CPU.

Android will warn you, because this is a sideload.
You will be asked to allow installs from whatever app you downloaded with (usually your browser), which means a trip into Settings the first time.

Releases from 0.80.0 onward carry only the apk; older ones also list an `.aab`, which is a Play Store upload format and cannot be installed on a phone.

After that, slim-m tells you when a newer release is out and offers an Update button.
It downloads the new apk, checks it against the release's signed manifest, and opens Android's installer for you to confirm.
The first time, Android asks you to allow installs from slim-m, the same trip into Settings as the first install.
A release from before 0.126.0 has no apk in its manifest, so on those the button opens the releases page instead.

### Google Play internal testing

Play testing is by invitation.
Join the test at <https://play.google.com/apps/internaltest/4701690674033835342> and install slim-m from Play.
Play delivers updates, and the app does not offer its own.
Play re-signs the app, so a copy from Play cannot be updated with the apk above; uninstall one before switching to the other.

## iPhone

Get slim-m from [the App Store](https://apps.apple.com/app/id6794496135), on an iPhone or an iPad.
There is no way to sideload on iOS, so there is no file to download.

The store version can be a little behind the other systems, because Apple reviews each one first.
Test builds go out through TestFlight, for people a maintainer has invited.

## Updates and uninstalling

What updates itself and what does not depends on how you installed it.
A desktop app checks the latest client release for a signed `manifest.json`, and only an install the updater itself laid out will replace itself from it (decision [0041](decisions/0041-per-user-installs-and-signed-self-update.md)).
A release published without `manifest.json` and `manifest.json.sig` cannot be updated to; the client's fetch of `manifest.json` fails and nothing is downloaded.

On a package-managed install (rpm, deb, Flatpak) the update chip does not open GitHub.
It opens a short view that says the new version arrives through the package manager, with the command to copy, and a secondary "Check GitHub" button for reading the release or installing by hand.
The repository can lag the GitHub release, so GitHub is never the lead there.
Per-user installs keep their own update path.

| Install | How it updates | How to remove it |
| --- | --- | --- |
| Fedora COPR rpm | `sudo dnf upgrade --refresh slim-m-client`; never replaced by the app | `sudo dnf remove slim-m-client` |
| Flatpak | Download the new bundle and install it over the old one; there is no remote | `flatpak uninstall top.npcserver.slimm` |
| Linux tarball, run in place | Not updated; download the next one | Delete the folder |
| Linux tarball via `install.sh` | In the app, from a signed manifest | Run `~/.local/share/slim-m/uninstall.sh` (add `--remove-data` to delete your data in `~/.local/share/top.npcserver.slimm` and the cached media in `~/.cache/top.npcserver.slimm` too) |
| Windows via setup or `install.cmd` | In the app, from a signed manifest | Uninstall in Apps & Features (setup; it closes a running slim-m and asks whether to remove your data in `%APPDATA%\top.npcserver\slim-m` too), or, for the zip, run `%LOCALAPPDATA%\slim-m\uninstall.ps1` (`-RemoveData` also deletes that data folder) |
| Windows, run from the unzipped folder | Not updated until you choose "Install for automatic updates" in Settings > About | Delete the folder |
| macOS app in `~/Applications` | In the app, from a signed manifest; never run on a real Mac yet, so treat it as unconfirmed | Drag the app to the bin |
| Android from Google Play | By Play | Uninstall as any app |
| Android apk | In the app, from a signed manifest, with Android's installer confirming | Uninstall as any app |
| iPhone or iPad | By the App Store, or by TestFlight for a test build | Delete the app |
| Web client | Reload when the page offers it | Nothing installed |

A per-user install keeps the previous version until the new one has run for 20 seconds.
On Linux and Windows the launcher moves back to the previous version on the third start of a new version that has not yet run cleanly, and the app says so.
The macOS app counts its own starts and moves the previous bundle back at the same point.
A system-wide copy (rpm, flatpak, `Program Files`, a machine-wide `/Applications`) is never modified by the app.

## Signing in

However you installed it, the first run asks for the space's address and, if the space is invite-only, a code.
Both come from whoever runs it.

The app remembers each space's key the first time you connect.
If a space ever answers with a different key, you get a full-screen warning, "This isn't the server you joined before", with five words.
Ask the space's admin to read you the words from their server log or space settings.
If they match, "Trust the new server" carries on; if not, "Go back".

Forgotten passwords are handled by the space's admin, not by email: they issue you a one-time reset code, and "Trouble signing in?" on the sign-in screen is where you spend it.

If you are the admin doing the issuing, it is **Space settings -> Members -> Signing in**, or the same action on the member's own profile.
It needs the administrator permission, and the code is legible once, so hand it over before closing the sheet.

A reset code does not touch two-factor authentication.
If you turned two-factor on and lost both your authenticator and your recovery codes, an admin has to clear it from your profile card (**Clear two-factor...**).
[OPERATING.md](OPERATING.md#two-factor-authentication) says what that does, and what happens when the person who lost the factor is the only admin.

## Which file is which

A release page lists several files, and most of them are not for you:

| File | What it is |
| --- | --- |
| `slim-m-client-<version>-1.fc44.x86_64.rpm` | Fedora package, but prefer the `dnf copr` route above |
| `slim-m-client-<version>-linux-amd64.tar.gz` | Linux, extract and run, or `install.sh` for a self-updating install |
| `slim-m-client-<version>.flatpak` | Linux flatpak bundle |
| `slim-m-client-<version>-windows-x64.zip` | Windows |
| `slim-m-setup-<version>.exe` | Windows installer, per user, no administrator rights |
| `slim-m-client-<version>-macos.zip` | macOS |
| `slim-m-client-android-arm64-v8a.apk` | Android, this is the one you want |
| `slim-m-client-android-armeabi-v7a.apk`, `slim-m-client-android-x86_64.apk` | Android on 32-bit phones and on emulators |
| `SHA256SUMS`, `SHA256SUMS.android` | checksums for every download above; the Android file lists only the apks |
| `manifest.json`, `manifest.json.sig` | the signed list the desktop app updates from; not for you to open |

To check a download matches what was published, compare it against the checksums file:

```bash
sha256sum -c SHA256SUMS --ignore-missing
```

---

**Running the beta rather than joining it?**
[`docs/BETA-TESTERS.md`](BETA-TESTERS.md) is what to tell a tester before they start, and what to ask them afterwards - including the four iOS paths and the Android call path that no real device has ever confirmed.
