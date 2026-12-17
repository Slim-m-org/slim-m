# Keeping data from a web app

A module's web app (`web.app`, see [building-modules.md](building-modules.md#webapp)) can keep data on the Space's server.
There is no database to set up, no account to make and no key to hide: the page asks over the socket it already has, and the server knows which member is asking.
The same data is there on every device and platform the member uses.

## Two halves

- **Private**: only the member's own page can read or write it. Settings, progress, drafts.
- **Shared**: everyone who can open the app can read it, with the writer's display name, even when the writer is offline. Only the writer's page can change it. Leaderboards, levels people made, profiles, turns in a slow game.

The shared half needs one line in the manifest, which the admin is told about at install:

```json
"web_app": { "title": "My Game", "shared_data": true, "artifact": { ... } }
```

Adding it in an update asks the admin to approve the app again.

## With the helper

[`store.js`](https://github.com/Slim-m-org/slim-addons/blob/main/modules/_template/web/src/store.js) in slim-addons wraps the frames below.

```js
const store = createStore((frame) => socket.send(JSON.stringify(frame)));
// For every message from the socket; it ignores what is not its own.
store.receive(message);

await store.set("settings", { volume: 0.5 });
const { value } = await store.get("settings");

await store.shared.set("score", { best: 120 });
const everyone = await store.shared.list({ key: "score" });
// [{ key, value, version, name: "Ann", by: "3fa9...", mine: true }, ...]
```

To change a value that another window might change too, use `update`.
It reads, calls your function and writes, and does it again if somebody else got there first:

```js
await store.update("stats", (old) => ({ wins: (old?.wins ?? 0) + 1 }));
```

## The frames

Send `{"t":"store","id":<number>,"op":...}`. The answer is `{"t":"store","id":<the same>,"ok":true,...}`, or `"ok":false` with `error`.
Add `"shared":true` to any of them for the shared half.

| `op` | Also send | Answer |
| --- | --- | --- |
| `get` | `key` | `d`, `ver`. Nothing there is `d` null and `ver` 0. |
| `set` | `key`, `d` (any JSON), `ver`? | `ver`, the new version. |
| `delete` | `key`, `ver`? | `ver` 0. Deleting nothing is fine. |
| `keys` | | `keys`, your own, in order. |
| `list` | `key` or `prefix` or neither, `after`? | `entries` and `next`. Shared only. |

- `get`, `set`, `delete` and `keys` are always about your own member, in either half. `list` is how you read everyone's.
- A `list` entry is `{"key","d","ver","name","by","mine"}`. `by` is the same for one person every time, differs in every module, and is not their account id.
- `list` gives up to 50 entries, ordered by key and then by who wrote first. Pass `next` back as `after` for more; null means that was all. Sorting by score is yours to do.
- `ver` in a write means "only if it is still at this version", and 0 means "only if nothing is there". Treat versions as opaque: compare them, do not count with them.

`welcome` carries `store`: `{"shared","max_value_bytes","max_keys","max_bytes"}`.
A server too old to have a store leaves it out and does not answer, so check for it and carry on without.

## Limits and errors

A value is at most 2048 bytes as JSON. A member may hold 64 keys and 64 KiB in one module, both halves together.
A key is 1 to 64 characters of `A-Z a-z 0-9 . _ : / -`.
A member may ask 5 times a second with a burst of 40, across everything they have open.
The whole frame must fit in 4096 bytes: a longer one closes the connection instead of answering `too_big`, so check a value's size against `max_value_bytes` first. The helper does.

| `error` | What to do |
| --- | --- |
| `too_big` | The value is over the limit. Split it over several keys. |
| `full` | Delete keys you no longer need. |
| `changed` | Another window wrote first. The answer has the current `d` and `ver`; redo your change on it. |
| `busy` | Too many requests. Wait a second. |
| `bad_key`, `bad_request` | A mistake in the page. A frame that is not valid JSON, or has no whole number `id`, gets no answer. |
| `not_shared` | The manifest does not have `shared_data`, or the module was installed before the server knew about it and needs installing again. |
| `failed` | The server could not do it. Nothing was written. |

## What you can rely on

- Nobody else's page can read a member's private data or change any of their data.
- It survives updates of your module, server restarts and backups. It goes when the module is removed, when the member deletes their account, or when an admin clears the module's data.
- Check what comes back like any other input: an older version of your page may have written it, and shared values were written by other people's pages. Never put one into `innerHTML`.
- A page writes its own member's values, so somebody with a modified page can give themselves a false score. They cannot touch anyone else's. Fine among friends; not proof for a prize.
