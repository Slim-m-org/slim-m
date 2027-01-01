<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0174 - Your Spaces follow you, kept locked in the official Space

Status: accepted, 2026-12-29.
Builds on decision 0068, which keeps the list of Spaces on the device only.

## The ask

The owner, 2026-12-28: "spaces dont sync between clients, so not sure whether they should or we should have the space still appear signed out for the user on a new device so they dont have to go back to main sign in page and can just log in".
About a locked list in every Space: "would this imply that my work space for example would know about my gamer space and my other private sapces?"
About one Space the person picks, 2026-12-29: "im not a fan of letting the spaces handle it ... maybe perhaps we only trust the offical space to handle it for now?"

## Why the official Space and no other

- Anybody can run a Space. Whoever runs the one that keeps the list also receives the password that opens it at every sign-in, so "any Space you trust" asks people to judge an operator they may not know.
- The people behind the official Space already make the app. Somebody who does not trust them with a locked list should not run their app either, so this adds the least new trust.
- With one fixed address there is nothing to pick, nothing to move, and no other Space the app would ever ask.

What it costs: an account in the official Space, and one place that has to be up. While it is away everything goes on as before; only new devices and changes wait.

## Which Space that is

- The address the app itself carries (`officialServerProvider`), compared by scheme, host and port, and only over https.
- Never by a name, by what a server says about itself, or by where it redirects to.
- The app asks, reads and writes nothing about a list anywhere else, whatever is served there. The password typed for another Space never reaches this part of the app.
- A server serves the routes only with `SLIMM_SPACE_LIST=on`, which is off by default. Switching it on elsewhere does nothing for anybody.

## The list

- One switch under Settings > Account and security, the same in every Space: "Remember my Spaces". It is off until somebody switches it on. Without an account in the official Space it says that one is needed and shows the way; nobody is signed up or joined by it.
- An entry is the address, the Space's name and the username. Never a password, a session, an icon or the security words, which each device checks itself. The official Space is not on the list.
- A single Space can be left off. That is written into the locked list too, so the other devices do not add it again.
- Trial accounts are not listed, since nobody can sign back in to one.
- The address is shown under the name wherever a Space is offered, in full, as anybody can give a Space any name. Names and usernames are cut to one line of at most 64 and 32 characters, without line breaks or marks that turn the direction of text, when they are written and when they are read.
- Tapping an offered Space opens sign-in with address and username filled in. Nothing is asked of a Space before it is tapped, so its operator does not learn of the new device from the list.

## A new device asks first

- After signing in to the official Space, a device that did not follow the list yet asks one question: "slim-m.space remembers your Spaces", with "Show them" and "Not now". It says that the Spaces already on this device are saved there at once, and later ones too: somebody with a work Space on this computer has to know before the yes.
- Until the yes nothing of the list is shown, kept on the device or written.
- "Not now" stands for that account on this device, also after signing out. It is kept as a hash that names neither. The switch in the settings still opens the list.
- A list that the password does not open is not mentioned and changes nothing. The settings say that there is one.

## The lock

- The key is Argon2id of the password in the official Space: 19 MiB, 2 passes, 1 lane, the parameters the server uses for passwords, with a random 16-byte salt of its own and `slim-m space list v1` plus the account's id as associated data. Without that data a server could hand the app the salt of the stored password hash and would already hold the key.
- The list is sealed with XChaCha20-Poly1305 and a random nonce. Both come from the `cryptography` package the app already ships, and work the same in the browser.
- Bytes: version `1`, salt (16), nonce (24), then the sealed text. Version, salt and account id are authenticated. The parameters belong to the version and are not in the blob, so a server cannot weaken them.
- The text is always filled up to 16 KiB, so its size says nothing about how many Spaces there are. That holds well over fifty. The server refuses more than 32 KiB.
- An app that meets a newer version leaves the blob alone and says so.
- Making the key takes about a second in a browser, on the page's own thread but in short steps: the longest pause measured was 76 ms. A line says that the list is being opened, and a password change shows as working until the list is locked again.

## Reading it back

- A session alone does not get the bytes, so that a stolen one cannot be used to guess the password somewhere else. It learns only whether there is a list and when it changed.
- `POST /me/space-list/open` takes the password, counted like any other try, or a proof: HMAC-SHA256 of `slim-m space list v1 read` under the key. Only a device that opened the list can make it. The server keeps the SHA-256 of the proof, sent along with each write.
- So devices that follow the list go on without asking for the password, and the one that just signed in uses what was typed.
- "Download my data" says when the list last changed and leaves the locked bytes out: an archive ends up in more places than they may, and the app shows the list itself.

## Where the password comes from

The app has it only while somebody types it, and it is never kept. The key is kept in the device's key store, beside the session.

- Switching it on asks for the password, and the server checks it, since a typing mistake would lock the list with a key nobody knows.
- Signing in with a password on another device makes the key right then. The second factor changes nothing.
- A device that was signed in before the list existed shows "Not opened on this device" and asks for the password once.
- There is no sign-in without a password today: the portal and the link to Discord, Slack or Steam (0166) only confirm who an account is, and a passkey does not exist. A trial account has no password and is told to set one first. A future sign-in without a password would take the same way as the point above.
- Changed password: the device that changed it locks the list again with the new one. Where it has no key, as in a browser after a reload or before the list was opened there, the current password from the same form opens it first; that alone does not make the device follow the list. The other devices are signed out by the change and open it when they sign in.
- Password reset by an admin: nobody can open the old list with the new password. A device that had it still knows its key and its Spaces, and locks it again when it signs in. With no such device left, the person can start a new list.

## In a browser

Decision 0141 keeps the sign-in out of the browser's storage, where any script on the page can read, and this follows it.

- The key stays in memory, never in storage. After a reload the Spaces are still shown, and the settings say that this browser asks for the password after each reload before the list is followed again.
- Where a browser keeps no sign-in at all, on another address than the official one or without https, the list stays in memory too.

## Two devices

- Each Space has one record: listed, removed or left off, with the time of that change. Records are filed under a hash of the address, so a removed Space's address is gone.
- For each Space the newest record wins, and at the same time a removal wins. A new change is always stamped later than the record it replaces, so a clock that is behind cannot undo it.
- A record stamped more than a day ahead of the device's clock is not believed, as nothing later could ever beat it. It is not written over by itself either, or its device would write it back for ever.
- A device writes about a Space only when its own account there changed since it last did. Two people's accounts, or two names for one Space, then do not write over each other.
- A write names the revision it was made from. The server refuses it when another device was faster, and the app merges and tries again.
- The account's other open devices are told that the list changed, without saying what changed.
- A change that has not reached the official Space says so where it was made, in the switcher and in the settings, until it has.

## Removing a Space

- It asks: this device, or all devices.
- "All devices" does sign the others out, because that is what the words say. It is never silent: the row stays in the switcher as "Signed out by another device" until somebody signs in again or takes it away. Taking it away removes only the note: joined again on another device, the Space is offered here again.
- It never costs anything: with an unsent message, a draft or a running call there, the sign-out waits until that is over, and it asks only this device again meanwhile. It also waits until the Space has said who is signed in there, since nobody can sign back in to a trial account.
- A first look at a list signs nobody out. A device keeps the Spaces it is signed in to, even one removed elsewhere before.
- Removals are kept while there is room, at most 100.

## Going away

- Should the official server ever switch `SLIMM_SPACE_LIST` off again, devices that follow a list say so in one line and can switch it off themselves.
- Switching it off deletes the blob at once. Devices keep the Spaces they already show.
- Signing out of the official Space forgets the key on that device and takes the Spaces nobody signed in to there out of the switcher, so a borrowed computer does not keep them.
- Deleting the account deletes the blob with it. A backup keeps it, locked, until the backup is gone.

## Who sees what

| Who | Sees and can do |
| --- | --- |
| Every other Space | Nothing, not even that a list exists. Serving one, or claiming to be the official Space, changes nothing |
| Somebody with a stolen session of the official Space | That a list exists and when it changed. Can delete it or write rubbish over it, which devices notice; cannot read it |
| Somebody with a stolen database, or a backup | That this account keeps a list and when it last changed. The contents only after guessing the password, at the same cost per guess as the stored password hash |
| Admins of the official Space, in the app | Nothing |
| We, who run the official server, without changing it | When the list is read and written, from which address and device, and its fixed size. Can hand out an old copy, which a device that knows better writes again and which after a password change only gives "Not opened on this device", or delete it, which looks like switching it off |
| We, if we changed its program | The password, when it is next typed, and with it the list: every Space's address, its name and the username there |
| We, with that password | Could also write the list. A false address could be offered under a familiar name: the row and the sign-in show the address, and a new Space's key is checked like any other, but somebody who overlooks both would type a password there. A removal could sign devices out, with the note and only where nothing is lost. A change could be held back |

The app cannot prevent the last two, because every sign-in sends the password. The setting says so, and that it is us.

## The profile

- While creating an account, somebody who is signed in to another Space can choose that profile under "Start from". "New profile" is the other choice, and decision 0175 says when a profile is chosen already.
- It copies once: display name, pronouns, about text, profile colour, ring, call tile with its own picture where it stands on one, picture and banner. The username is filled in and can be changed.
- Never the nickname in a Space, the status text, roles, linked accounts or anything about signing in. The new Space is not told where the profile came from.
- The app reads from one Space and writes to the other through the ordinary profile routes, so older servers work.
- Each part is sent on its own, so a refused picture does not lose the rest. What did not come over is remembered on the device and offered again under Settings > Profile.
- The same page has "Copy from another Space" with a preview before anything is replaced.
- Pictures that were refused only because the account is new are sent once more by themselves when its first hours are over, once per start and without a word. Only the very pictures the person agreed to: one they set in the new Space since, changed in the old one, or that belongs to somebody else signed in there by now is not sent. Anything else waits for the person.
- What was noted about a copy goes from the device when the person signs out.

## Left out

- A list in every Space, and one in a Space the person picks. The second was built first and taken out again for the reasons above.
- For later: moving the Spaces from one device to another by a code, without any server.
- Copying sign-ins to a new device.
- Keeping profiles the same everywhere.

## Added 2026-12-30

While joining, the profile is chosen already when exactly one other Space is signed in, and is still copied only when the account is made (decision 0175).
