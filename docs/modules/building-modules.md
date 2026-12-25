# Building a slim module

This is the guide for writing a module that runs on a slim deployment.

A module is a small, sandboxed WebAssembly program.
It receives an input and returns an output, and by default it can reach nothing else - no network, no filesystem, no host state.
That constraint is the base of the security model, and it is what lets a deployment run community-authored code at all.
An admin can approve a module for mediated host capabilities on top of it (storing data, posting, fetching from named sites, running on a timer, receiving events, reading call history); see [Host capabilities](#host-capabilities).

Read `docs/decisions/0021-modules-and-the-dock.md` for why the system is shaped this way, and `docs/decisions/0022-module-extensibility-and-evolution.md` for how it grows.
This document is the practical how-to; those two are the reasoning.

Not sure whether your idea is a module or a bot? See `docs/decisions/0035-module-or-bot.md`.

## What a module can do

A module extends slim through a small set of bounded contracts.
It never patches slim, and slim never learns what any particular module does.
Everything a module offers is declared in its manifest as an *extension point*, and slim only ever routes a request to it and renders whatever comes back.

Today a module can:

- Register a **command** that runs on demand and returns text.
- Offer a **code-block runner** so a fenced code block in chat grows a Run button.
- Offer a **slash command** the composer surfaces as `/name`.
- Offer an **app** a member launches into a channel as a live, shared surface.
- Draw an interactive **scene** (a board, a chart, a small game) as its output, instead of plain text.

With an admin's approval a module can also:

- store a little state on the host (`kv.store`),
- post a message as the person who ran it (`message.post`),
- make HTTP requests to sites its manifest names (`net.fetch`),
- run one of its commands on a timer with nobody asking, posting as itself in a channel the admin picks (`schedule`),
- be told when something happens: a message, a reaction, a member joining or leaving, a voice call ending (`events`, handled by the `@event` command),
- keep structured data in its own small database (`data.store`),
- read a durable log with a cursor, so nothing is lost while the server was down (`log.read`).

Without needing approval, a module can also declare **settings** an admin edits on its Dock screen, and **slots** that show content on member profiles and next to names (answered by the `@slot` command).

Those last pieces are what make a module reactive.
They are covered in [reactive-modules.md](reactive-modules.md), which is the guide to read after this one.

A module cannot hold a connection open, and it never sees a secret: a secret setting is only ever substituted into a `net.fetch` header by the host.
See [Host capabilities](#host-capabilities), and decision [0035](../decisions/0035-module-or-bot.md) for when a bot is the better home.

## Quickstart

A module is any wasm binary that follows the ABI below.
The examples here are Rust compiled to `wasm32-unknown-unknown`, which is the toolchain the reference modules in [slim-addons](https://github.com/Slim-m-org/slim-addons) use, but nothing in slim requires Rust.

A minimal module that echoes its input back:

```rust
// src/lib.rs
use std::alloc::{alloc as sys_alloc, Layout};

/// The host calls this once to get somewhere to write the request.
#[no_mangle]
pub extern "C" fn alloc(len: i32) -> i32 {
    let layout = Layout::from_size_align(len as usize, 1).unwrap();
    unsafe { sys_alloc(layout) as i32 }
}

/// The host writes the request at `in_ptr`/`in_len`, then calls this.
/// Return a packed `(out_ptr << 32) | out_len` pointing at the response.
#[no_mangle]
pub extern "C" fn run(in_ptr: i32, in_len: i32) -> i64 {
    let request = unsafe {
        std::slice::from_raw_parts(in_ptr as *const u8, in_len as usize)
    };
    // The request is {"command", "input", "caller": {"id"}, "entropy"} as UTF-8 JSON.
    // Echo a success response of the same shape the host expects.
    let response = br#"{"ok":true,"output":"hello from a module"}"#;
    let ptr = response.as_ptr() as i64;
    (ptr << 32) | (response.len() as i64)
}
```

```toml
# Cargo.toml
[package]
name = "echo"
version = "0.1.0"
edition = "2021"

[lib]
crate-type = ["cdylib"]

[profile.release]
opt-level = "s"
lto = true
```

Build it:

```bash
cargo build --release --target wasm32-unknown-unknown
# -> target/wasm32-unknown-unknown/release/echo.wasm
```

That wasm plus a manifest (below) is a complete module.
The reference modules parse the request and build the response with `serde_json` rather than by hand; the raw version above is only to show that nothing magic is happening.

There is a ready-to-copy starter in `slim-addons/modules/_template/`, which is the fastest way to begin.

## The module ABI (v1)

A module is a wasm binary that **exports exactly two functions and one memory, and imports nothing at all** - or, once an admin has approved a host capability for it, exactly one function, `slim.host_call` (see [Host capabilities](#host-capabilities)).
Any other import is refused at install time rather than sandboxed, because the point of the model is that a module has no ambient authority to sandbox in the first place.

- `memory` - the module's exported linear memory.
- `alloc(len: i32) -> i32` - reserve `len` bytes inside the module's own memory and return a pointer to them.
  The host calls this once, before `run`, to get somewhere to write the request.
- `run(in_ptr: i32, in_len: i32) -> i64` - given the request the host just wrote at `in_ptr`/`in_len`, return a packed `(out_ptr << 32) | out_len` pointing at the response.
  The response may live anywhere the module likes: its own static data, a second `alloc`, or the input region reused in place.

The host writes a UTF-8 JSON request into the region `alloc` returned, calls `run`, and reads `out_len` bytes back at `out_ptr` as a UTF-8 JSON response.
The host only moves bytes; it has no opinion about what is inside them beyond the request/response shapes below.

The ABI is versioned as v1.
A different execution contract would be a new ABI version, not an edit to this one.

## The command protocol

Every extension point that runs is, underneath, a call to one of the module's commands.

The **request** the host writes is a JSON object:

```json
{ "command": "roll", "input": "2d20+3", "caller": { "id": "9f2c...e1", "name": "Ada" }, "entropy": "4b0d...a7", "now_ms": 1760000000000 }
```

- `command` is the name of a `command` extension point the module declared.
  Two names are reserved for the host: `@event` delivers a pushed event and `@slot` asks for slot content, both described in [reactive-modules.md](reactive-modules.md).
- `input` is a string whose meaning is entirely the module's own - a code snippet, a dice notation, a JSON blob, whatever the command wants.
- `caller.id` is an opaque, stable id for whoever ran the command.
- `caller.name` (add-on API 7, optional) is the name other members see for them in this space: their nickname here, else their display name, else their username.
  It is a snapshot taken when the run started, it is not unique and it changes, so show it but never key on it; a host below level 7 never sends it, and it is left out when the account cannot be read.
  A run in a shared room (`room.state`) never carries it, so a room module cannot learn who is playing.
- `entropy` is 32 hex characters of fresh randomness, new for every run and unrelated to who ran it.
  A module has no random source, so mix it into your seed when a command should vary, such as a die roll.
- `now_ms` is the host's wall clock when the run started: UTC, milliseconds since the Unix epoch.
  A module has no clock of its own (inside the sandbox `Date.now()` and `SystemTime::now()` are frozen or unavailable), so this is the only way to know the time: "post at 9am", countdowns, birthdays, a focus timer.
  It is a plain number; there is no time zone, so work in UTC or keep a zone offset in the module's own `kv.store`.
  Like `entropy` it is additive at ABI v1: a module built before it existed ignores it.
- `settings` is an object of the admin's values for the module's declared settings, with the manifest defaults filled in and secrets left out.
  It is absent when the module has no values.

### Who is calling

A module is told who is asking by `caller.id`, and at add-on API 7 and up by `caller.name` as well.
There is no user id, no space, no roles and no permissions in the request.
The id is a lowercase hex string derived from the module and the user.
It is the same for one person across runs of the same module, differs between people, and differs between modules for the same person.
It is not a user id and cannot be turned back into one: it is keyed with a secret only the deployment holds, so it also differs between deployments.

Use it to dedupe against yourself, for example "one vote per person" in a poll.
Do not treat it as authentication or as a way to act as the person.
A module cannot post, read or spend anything on someone's behalf through it.
To notify a person it has seen as a caller, write `{{mention:<caller id>}}` in a `message.post` (see [`message.post`](#messagepost)).
A module that runs at all was already allowed to by its permission, so "does the caller hold the permission" is always yes and is not sent.

The field is additive and the ABI stays v1.
Read the fields you need and ignore the rest, so a module built before `caller` existed keeps working.
A module cannot remember ids between runs unless an admin approved `kv.store` for it, so keep them in the state you round-trip through `input` or ask for that approval.

This is separate from the call context in [0023](../decisions/0023-mediated-host-capabilities.md).
That context (module, space, invoking user, channel) is what the host holds to gate a `host_call` capability, and it is never handed to the module.
The reasoning is in [0038](../decisions/0038-module-caller-id.md).

The **response** the module returns is a JSON object, one of two shapes:

```json
{ "ok": true,  "output": "..." }
{ "ok": false, "error": "..." }
```

- On success, `output` is the module's result as a string.
  If that string happens to be a [scene](#the-scene-contract), slim paints it; otherwise it is shown as text.
- On failure, `error` is a human-readable message.
  A failure here is the module's own "I could not do this" (a syntax error in the snippet, say) - not a host refusal.
  Host refusals (not installed, not enabled, no permission, out of fuel) never reach the module and are surfaced separately.

## The manifest

A module is described by a `manifest.json`.
This is what slim validates at install time and persists; it is the contract's source of truth.

```json
{
  "schema": 1,
  "id": "dice",
  "name": "Dice",
  "version": "0.3.0",
  "summary": "Roll dice notation like 2d20+3.",
  "description": "A longer explanation shown on the module's Dock page.",
  "author": "you",
  "homepage": "https://github.com/you/your-addons",
  "runtime": {
    "backend": "wasm",
    "limits": { "memory_mb": 64, "wall_ms": 2000, "fuel": 200000000 }
  },
  "artifact": {
    "kind": "wasm",
    "path": "modules/dice/0.3.0/module.wasm",
    "sha256": "<64 hex chars>"
  },
  "permissions": [
    { "key": "roll", "name": "Roll dice", "description": "Roll dice in this space." }
  ],
  "capabilities": ["command.register"],
  "extension_points": [
    { "kind": "command", "name": "roll", "permission": "roll", "description": "Roll dice." },
    { "kind": "slash-command", "name": "roll", "permission": "roll", "command": "roll", "description": "Roll dice like 2d20+3." }
  ]
}
```

Field by field:

- `schema` - the manifest envelope version, currently `1`.
  A version slim does not recognise is rejected cleanly.
- `id` - a safe slug (lowercase letters, digits, hyphens), unique in a registry, and stable across versions.
  It is also the natural `/id` keyword for an [app](#app) launch.
- `name`, `summary`, `description`, `author`, `homepage` - shown on the module's Dock page. `name` and `summary` are required.
- `version` - a version string; bumping it is how an upgrade is offered (see [Publishing](#publishing-a-module)).
- `runtime.backend` is `"wasm"`. `runtime.limits` is optional and each field within it is optional; see [Limits](#limits-and-the-security-model).
- `artifact.path` is the wasm's path within the registry, and `artifact.sha256` is its SHA-256, which slim pins - a mismatch refuses to run.
- `permissions` are the permission keys this module introduces.
  A deployment's admins grant these to roles; nobody, not even an administrator, holds a module's permission implicitly.
- `capabilities` are strings a module declares it wants.
  The host implements seven, and an admin approves each one per install; see [Host capabilities](#host-capabilities).
  Declare only what you actually intend to use.
- `addon_api` is `1` when the manifest uses `subscriptions`, `data`, `settings` or `slots`.
  A server that supports a lower number refuses the module with a clear reason, and an older server ignores the field.
- `network`, `schedules`, `subscriptions`, `data`, `settings` and `slots` are the optional sections for the capabilities and platform pieces above.
  `subscriptions`, `data`, `settings` and `slots` are described in [reactive-modules.md](reactive-modules.md).
- `extension_points` are what the module offers, covered next.

## Extension-point kinds

Each extension point has a `kind`, a `name`, and an optional `description`.
Every kind slim knows gates on a declared `permission`; the runner-like kinds also name the `command` they invoke.
A kind slim does **not** recognise is accepted and stored, then ignored - so a client that learns a future kind can use it while older servers simply carry it, and a module can target the future without waiting for every deployment.

### command

Runs on demand and returns text (or a scene).

```json
{ "kind": "command", "name": "roll", "permission": "roll", "description": "Roll dice." }
```

- `permission` (required) names one of this manifest's own `permissions[].key`.
- `name` is the command name the request's `command` field carries.

A bare `command` is not, by itself, visible anywhere in the UI - it is the thing the runner-like kinds below invoke.
A module that only wants a command reachable through the Dock's own run panel needs just this.

### code-block-runner

Grows a Run button on a fenced code block in chat.

```json
{ "kind": "code-block-runner", "name": "Run in chat", "permission": "run", "command": "run", "language": "javascript" }
```

- `command` (required) names a `command` extension point this manifest also declares.
- `language` (required in practice) is the fence tag this runner matches (`js`, `python`, ...).
  It is optional in the schema, but a runner that omits it now matches **nothing** rather than everything.
  That changed in #1211: a wildcard runner was handing a `python` block to a JavaScript engine, so a runner is offered only for a language it named.
  The client normalises case and applies a small alias map (`js` -> `javascript`) before comparing.

When a member runs a block, the result is stored against the message and broadcast, so everyone viewing sees the same output without rerunning it.

### slash-command

Offered in the composer as `/name`.

```json
{ "kind": "slash-command", "name": "roll", "permission": "roll", "command": "roll", "description": "Roll dice like 2d20+3." }
```

- `name` is the keyword the composer offers as `/name`; a member types `/roll 2d20+3`.
- Everything after the keyword is handed to the command as its `input`.

### app

Launched into a channel as a message that renders as the module's own interactive surface, shared across everyone viewing it.

```json
{ "kind": "app", "name": "Game of Life", "permission": "play", "command": "life", "description": "Launch a live board in the channel." }
```

- `name` is what the composer's apps menu shows.
- The launch also has a `/id` alias (the module's `id`), so `/game-of-life` launches it.
- A launch runs the command once with an empty `input`, so a well-behaved app returns its initial frame for empty input.
  From then on the surface is driven entirely by the [interactive scene](#interactive-scenes) protocol, shared through the same stored-and-broadcast mechanism a code-block runner uses.

### panel

A persistent surface a member opens from the apps menu, kept beside the chat on a wide window and on its own page on a phone (decision [0132](../decisions/0132-dock-panels.md)).
It needs `"addon_api": 6`, and a module may declare at most 2.

```json
{ "kind": "panel", "name": "My checklist", "permission": "edit", "command": "checklist", "description": "Your own checklist, kept open beside the chat." }
```

- Only members holding `permission` see it, from `GET /modules/panels`.
- The panel runs `command` for the viewer alone: first with an empty `input`, then with each `{"action","state"}` its scene sends. Nothing is stored or broadcast; the client keeps the latest scene, so it is still there after the viewer switches channels.
- A top-level `refresh_ms` redraws it with the action `refresh` while it is open, within the same bounds as a shared scene.

### canvas-tile

A tile people place on a voice canvas, showing the module's shared scene. Add-on API 6.

```json
{ "kind": "canvas-tile", "name": "Scoreboard", "permission": "play", "command": "board", "description": "A shared scoreboard for the call." }
```

- `name` is what the canvas menu offers as "Add Scoreboard" and the tile's header shows.
- Anyone holding `permission` may place one; it then moves, resizes and is removed like a note.
- The tile runs `command` exactly like an [app](#app) surface: an empty input launches it, and every viewer of the canvas sees the same stored frame. The tile is 640 by 480 board units when placed, so draw a scene that reads at that size.

## The scene contract

A command normally returns text.
If instead it returns a string that is a JSON object tagged `"$slim": "scene/1"`, slim paints it as a scene.
This is a client-side reading of an ordinary output string - there is no separate wire type and nothing to declare.
A module opts in simply by choosing to emit one, and any output that is not a valid scene falls back to plain text.

```json
{
  "$slim": "scene/1",
  "width": 100,
  "height": 100,
  "background": "surface",
  "ops": [
    { "op": "rect", "x": 10, "y": 10, "w": 80, "h": 30, "fill": "accent", "r": 6 },
    { "op": "text", "x": 50, "y": 25, "s": "hello", "fill": "text", "align": "center", "size": 8 }
  ],
  "status": "a caption under the scene",
  "controls": [],
  "live": false
}
```

- `width` and `height` are the scene's own logical units; the painter scales them to whatever box it is given.
- The ratio between the long and short axis is clamped to **4:1** at parse, by growing the short axis, so an op keeps the coordinates you wrote it at and the scene gains empty room instead of being squashed.
  That is the most a 390 point phone card can show while the short side stays tall enough to see and aim at (98 points); a 1000:1 scene would otherwise be a 3 point sliver.
- Inline in a transcript a scene is drawn at most at most 360 points tall, whatever units `width` and `height` use.
  Coordinates in ops are in these units.
- `background` is an optional fill for the whole scene.
- `status` is an optional one-line caption shown under the scene.
- `ops` is the list of drawing primitives, painted in order (first is bottom).
  Anything past a ceiling is dropped, and the rest of the scene still draws.
  A scene may carry at most 1024 `text` ops, 8 `input` ops and 16 `controls`.

### Colours

A colour is either a literal `#rrggbb` or the name of a theme token, which the painter resolves against the viewer's theme so a scene looks native in light and dark alike:

`accent`, `surface`, `sunken`, `muted`, `text`, `border`, `danger`.

Prefer tokens; a module that hard-codes hex will look wrong in one theme or the other.

### Ops

| op | fields |
| --- | --- |
| `cells` | `cols`, `rows`, `data` (one char per cell, row-major, each a palette index `'0'`..), `palette` (list of colours), `gap`, `tap`, `alt`, and optionally `x`, `y`, `w`, `h` |
| `rect` | `x`, `y`, `w`, `h`, `fill`, `stroke`, `sw` (stroke width), `r` (corner radius), `tap`, `alt` |
| `circle` | `cx`, `cy`, `r`, `fill`, `stroke`, `sw`, `tap` |
| `line` | `x1`, `y1`, `x2`, `y2`, `stroke`, `sw` |
| `text` | `x`, `y`, `s` (the string), `fill`, `size`, `align` (`left`/`center`/`right`) |
| `path` | `d` (an SVG-style path string), `fill`, `stroke`, `sw`, `tap` |
| `input` | `submit` (the action name), `x`, `y`, `w`, `value`, `placeholder`, `max` |
| `image` | `x`, `y`, `w`, `h`, `b64` (a base64 raster image), `tap` |

`rect` and `circle` also take a `grad` instead of a flat `fill`; see below.

A `text` `size` is in scene units and is held to the scene's longer side, since text taller than the whole scene is not a label.
A `size` that is missing, zero or negative draws at 12.

`cells` is the workhorse for boards, heatmaps, and automata: a grid of palette indices drawn in one op.
By default it fills the whole scene.
Give it `w` and `h` (and `x`, `y`, which default to the origin) to place it, so a grid can be one part of a scene next to labels, buttons or other art rather than the whole of it.
Both the painting and the tap reading follow the box, so a tap outside it falls through to whatever op is underneath.
A `w` or `h` that is missing or not positive describes nothing, so the grid falls back to filling the scene rather than disappearing.
`cols` and `rows` are each capped at **128** and clamped at parse, so a grid asking for more draws at the cap rather than not at all.
That is where a cell stops being something a person can see or aim at - about three points across on a phone - and where one paint stays inside a frame; the largest grid any shipped module uses is 48 by 48.
An op slim does not recognise is skipped rather than failing the scene, so a new op is an additive change a newer client can use.

### Arbitrary shapes with `path`

`path` takes a `d` string in a subset of SVG's path grammar, so anything you can describe with lines and curves you can draw.

```json
{ "op": "path", "d": "M 10 80 C 40 10 65 10 95 80 Z", "fill": "accent-soft", "stroke": "accent", "sw": 2 }
```

The commands are `M` (move), `L` (line), `H` and `V` (horizontal and vertical line), `Q` (quadratic curve), `C` (cubic curve) and `Z` (close).
Lowercase means relative to where the pen is.
Coordinates are in the scene's own logical units, the same as every other op.

Three things to know:

- Arcs (`A`) and smooth continuations (`S`, `T`) are not in the grammar. Express them with `Q` or `C`.
- A `d` that stops making sense is truncated at that point rather than failing, and whatever parsed before it is still drawn. A letter the grammar does not know ends the path there, so a stray `A` costs you the rest of the shape - it does not mangle what came before.
- A path may carry a `tap`, hit-tested against its filled interior. A `tap` on an unfilled outline has almost nothing to land in, so give a tappable path a `fill`.

One path is capped at 512 steps. A scene is a small drawing, not an illustration format.

### Images with `image`

`image` carries a raster image inside the scene as base64:

```json
{ "op": "image", "x": 10, "y": 10, "w": 40, "h": 40, "b64": "iVBORw0KGgo..." }
```

It draws stretched to the rectangle you gave, so you control the aspect by choosing `w` and `h`. It can carry a `tap` like a rect.

This is the one op whose cost you choose rather than slim, so it is the one with hard ceilings:

- **the base64 string is capped at 88k**, about 64k of image. That is a sprite, an icon, a small chart. It is deliberately far too small for a photograph: a scene sits next to message attachments rather than replacing them, and a module with a real picture to show should post one.
- **eight images per scene.** Each is a decode, and a decode is the most expensive thing a scene can ask a client to do. A scene wanting a hundred is a scene that should be one image.
- a payload over either ceiling, or one that is not valid base64, or one slim cannot decode as an image, is **skipped** - the rest of the scene still draws.

Decoding is asynchronous, so an image appears a frame or two after the rest of the scene rather than instantly. It still paints in op order, so a rect you draw after an image covers it, exactly as it would cover a circle.

If you re-emit the same image every frame, it is decoded once. Slim keys the decode on the bytes, so an unchanged picture costs nothing after the first frame.

### Gradient fills

`rect` and `circle` take a `grad` in place of a flat `fill`:

```json
{ "op": "rect", "x": 0, "y": 0, "w": 100, "h": 40, "grad": { "from": "accent", "to": "bg", "dir": "v" } }
```

`from` and `to` are colours like any other - a theme token or a `#hex`. `dir` is `v` (top to bottom, the default), `h` (left to right) or `d` (diagonal).

Two stops only. If you need a third, draw two shapes.

A gradient wins over `fill` when both are set. A gradient missing either stop is not a gradient at all, and the shape falls back to its `fill` rather than disappearing - a flourish should never be able to take the shape with it.

### Asking for words with `input`

`input` puts a real text field on the canvas, so a scene can be answered in words rather than only in taps.

```json
{ "op": "input", "x": 10, "y": 40, "w": 80, "submit": "guess", "placeholder": "your guess", "max": 20 }
```

A submission arrives as the action `"guess:otter"` - the same colon-separated shape a tapped cell already uses - with the text trimmed.

Six things to know:

- **You declare where and how wide; slim decides how tall.** A module cannot describe a control that looks native at an arbitrary height, and a field that does not match the rest of the app is worse than one you could not place to the pixel.
- **You own the value.** Whatever `value` you send back in the next scene is what the field shows, so you can correct, clear or reformat what somebody typed. The one exception is a field they currently have focused: a scene arriving mid-typing leaves it alone rather than overwriting under their cursor.
- **`submit` is required** and must be non-empty, because nothing could report a submission otherwise. An op without one is skipped.
- **`max` is clamped** to 512 characters. The text rides back to you on every submission, so a module cannot ask for an unbounded one.
  It counts code points, what Rust's `str::chars` counts, so one family emoji is seven of them; the field cuts what is typed past it without a counter, since a counter would cover your scene.
- **`w` is held between zero and the scene's longer side**, and a scene carries at most eight fields.
- **Each field needs its own `submit`.** A later field that reuses a name is skipped, because slim keeps one text controller per name.

An `input` op carries no `tap`. A tap in its area goes to the field, never to the scene underneath it.

### Motion

A `rect`, `circle`, `line` or `text` op may carry a `sweep`, and slim plays it locally with no further call to your module.

```json
{ "op": "rect", "x": 4, "y": 12, "w": 3, "h": 68, "sweep": { "dx": 149, "secs": 2 } }
```

- `dx` and `dy` move the op.
  `dw` and `dh` grow a rect's width and height, or a circle's radius (`dw`).
- `secs` is how long it takes and `delay` how long before it starts.
  Motion is linear, happens once, then holds.
- A scene stops moving after 10 seconds, delay included.
  Eight ops per scene may move, and later ones draw still.
- A new frame restarts the motion, which is how a playhead advances one step per frame.
- With reduced motion, or with the app in the background, the scene just shows where everything ends up.
- A `tap` on a moving op hits the place it was declared, not where it is now.

See decision 0043 for why this is declared motion and not a timer you control.

## Interactive scenes

> **Scene state is not private, and it is not always trusted.**
> For a scene on a shared surface (an `app` launched into a channel), the host keeps the last scene it stored and hands the module *that* `state` on every press, ignoring any `state` the client sent.
> A member cannot forge a board by sending a different state, so a seat assignment or a turn counter in `state` is as trustworthy as the module's own logic.
> Everyone who can see the message can still read the `state` string in the stored scene, so do not hide a secret in it (the word-guess answer, a hand of cards): obscure data in `state` is derivable by anyone.
> For a scene that is not on a shared surface (a slash command that prints a scene, for instance), nothing is stored on the host, so `state` is whatever the client sends back.
> Treat it as untrusted input there: validate it, and never let it grant anything.
>
> Presses on a shared surface are applied one at a time, each to the frame the previous press stored.
> Two people pressing at the same moment therefore both count, and neither overwrites the other.
> A press that names no `action` is run as `{"action":"refresh"}` once the surface has a stored frame; only a surface with nothing stored yet is launched.
> A failed press (a host limit, a crash, or `ok: false` from the module) answers the person who pressed and never replaces the stored frame.

A scene becomes interactive by offering `controls` and carrying `state`, and by drawing ops with a `tap`.

```json
{
  "$slim": "scene/1",
  "width": 3, "height": 3,
  "ops": [
    { "op": "cells", "cols": 3, "rows": 3, "data": "000010000", "palette": ["sunken", "accent"], "tap": "toggle" }
  ],
  "controls": ["step", "clear"],
  "state": "<opaque string the module hands itself back>",
  "live": true
}
```

- `controls` is a list of button labels shown under the scene.
  A label slim has an icon for gets the icon: `play`, `step`, `random`, `clear`, `reset`.
  Any other label is drawn as that label, and pressing it sends the label back as the action, so you can offer a verb slim has never heard of.
  Those five names are therefore reserved, and `play` is the one to watch: it drives slim's own animation loop, repeatedly sending `step` while the scene stays `live`, rather than sending you an action called `play`.
  If you want a button that plays something once, call it something else (`music-box` calls it `play tune`).
  The buttons wrap onto another line rather than being clipped, so offering several is safe on a phone.
- A control may instead be one choice of several, shown as a dropdown: `{"label": "board size", "value": "beginner", "options": ["beginner", "intermediate", "expert"]}`.
  It shows `value` with a chevron, and picking another option sends that option as the action, exactly as a button of that name would; picking the one in force sends nothing.
  `label` names the choice for a screen reader and heads the phone sheet; a `value` that is not one of the `options` shows the label instead.
  A dropdown holds at most 16 options, repeats are dropped, and one with no usable option is skipped.
  A client older than 0.132 skips the object, so keep anything a player cannot do without reachable another way.
  `replaces` is how: list the buttons the dropdown stands for, and put those buttons in `controls` too.
  An older client shows the buttons, and a client that draws the dropdown leaves them out.
  Left-out buttons do not count toward the 16 controls, and a dropdown past the 16 is not drawn, so its buttons stay.
  A shared board is one stored frame that every viewer draws with their own client, so the frame has to carry both.
- `state` is an opaque string slim stores and hands back on the next call - it is how a stateless module remembers the board between frames.
  Put whatever you need in it (packed cells, a generation counter, a seed); slim never looks inside.
- An op's `tap` makes it interactive.
  A `cells` op with `tap: "toggle"` reports a tapped cell as the action `"toggle:row,col"`.
  A `rect` or `circle` with `tap: "spin"` reports the bare action `"spin"`.
- An op's `alt` (on `cells` and `rect`) is the action for a secondary press: a right click with a mouse, a long press with a finger.
  It reports like `tap` does, `"flag:row,col"` for a cell and the bare name for a rect, so a board can dig on a tap and flag on a right click.
  An op with no `alt` ignores a secondary press, and a scene with none keeps reading a held tap as a tap.
- `live` tells the client the scene can still change; a control press or tap while `live` re-invokes the module.

When a member presses a control or taps, slim calls the module's command again, with the `input` being a JSON object:

```json
{ "action": "step", "state": "<the state from the last scene>" }
```

The module reads `action` and `state`, computes the next frame, and returns a new scene (with a new `state`).
Return a scene with `live: false` to stop, or a non-scene/error to end with a message.
Because the frame is stored and broadcast, every viewer of the message sees the same evolving surface, and a long step runs once for everyone.

### Private scenes

A scene with `"private": true` at the top level answers only the person who pressed.
On an `app` the host runs the command as usual and sends the output back to that person, but does not store it as the message's frame and does not broadcast it, so everyone else keeps seeing the last shared frame.
The client shows a private frame in place of the shared one and holds shared frames back while it is up; a control that makes the module answer with a scene that is not private (Word Guess calls it `close`) brings the shared frame back.
A code block run is not a surface, so `private` is ignored there.

A private board must not live in `state`: on a shared surface the host hands the module the stored frame's state whatever the client sends.
Keep it in `data.store`, keyed by `caller.id`, which also means the viewer's copy decides nothing and cannot be forged.
A private frame is not stored, so it is gone on reload; give the player a control that asks for their board again.

Private scenes are add-on API 2: declare `"addon_api": 2` and a server that supports only 1 refuses the install ("update the server") rather than showing the board to the channel.
See decision 0099.

The Game of Life reference module (`slim-addons/modules/game-of-life`) is the worked example of this whole loop.

### Package files

An admin can save an installed module as one JSON file (`{"$slim":"module-package/1","manifest":{...},"artifact":"<base64 wasm>"}`) and install it elsewhere.
The file holds the manifest and the wasm only, never setting values, secrets or data.
An import gets the Dock's manifest validation, the sha256 check, a 16 MiB ceiling on the wasm (and an 8 MiB one on a `web_artifact`) and the same consent screen, and is recorded as not verified, from a file.

### Context, live scenes and timers

The run request carries `context.channel_id` when the run came from a channel, and `context.voice_channel_id` when the member is confirmed to be in that call, so a module can keep one timer per channel.
A shared scene with `"refresh_ms": 5000` is redrawn by the host every 5 seconds (clamped to 2 to 60 seconds) by running the same command with `{"action":"refresh","state":...}`, until a frame stops asking, fails, goes private, or half an hour passes without a person pressing anything.
For a moment that is not a redraw, answer with `"run_after": {"command": "phase_end", "after_ms": 15000, "key": "<channel id>"}`: the host runs that command once, at least 10 seconds later, as the module's own principal.
`"cancel": true` with the same command and key removes it.
This needs `schedule` approved, and a module may have 32 timers waiting.
A timer runs at most once: it is not retried when its run fails, when the server restarts during the run, or when the module is disabled at the time it comes due.
A timer armed from a channel (add-on API 7) runs against that channel: `context.channel_id` is that channel, and `message.post` posts there, as the module's own principal, only where that principal may view and send.
Where it may not, the post is refused and nothing is posted anywhere else.
A timer keeps that channel only when the member whose run armed it may view and send there at that moment; otherwise it is stored with no channel and its run posts nowhere.
If the channel was deleted by then the timer is dropped without running.
A timer armed from a thread posts in that thread.
A DM or group DM has no module principal among its participants, so a post there is refused.
A timer armed with no channel, and the daily `schedules`, keep posting to the admin's schedule channel.

## Limits and the security model

A module that has no approved capability is pure compute with zero host imports.
It receives an input and returns an output and can reach nothing else - not the network, not the filesystem, not other modules, not slim's own state.
This is deliberate and is the base of the security model; [Host capabilities](#host-capabilities) says what an admin's approval adds.

Every `run` call is held to resource limits, taken from the manifest's `runtime.limits` or these defaults when unset:

| limit | default | meaning |
| --- | --- | --- |
| `memory_mb` | 16 | linear-memory ceiling for the call |
| `wall_ms` | 1000 | wall-clock deadline; a command is a synchronous request-response, not a background job. A module that can call `net.fetch` always gets at least 6000, see [`net.fetch`](#netfetch) |
| `fuel` | 50,000,000 | roughly one unit per executed instruction, so this bounds a runaway loop |

The `memory_mb` ceiling also bounds the rest of what the host allocates for the module before it runs a single instruction.
A module may declare one memory and one table, and is one instance; a second memory, table or instance is refused when the module loads.
Each table element is charged 16 bytes against `memory_mb`, so the default allows a table of one million elements and a module declaring `(table 400000000 funcref)` is refused at load instead of costing the server gigabytes.
A response may be at most 1 MiB (`MAX_RESPONSE_BYTES`) whatever the memory ceiling, and a larger one is refused.

Wasm runs in slices of about a million fuel and the deadline is checked between slices, so a run that passes `wall_ms` stops within a few milliseconds and stops using CPU, rather than returning to the caller while the module keeps running until its fuel is gone.

What the default fuel buys for text processing depends on how many times the module walks the input, not on how big the input is.
Measured on a release wasm built with `wasm32-unknown-unknown` (`opt-level = "s"`), ASCII input, default 50,000,000 fuel, the largest input that still completes is roughly:

| passes over the input | `.chars().count()` | `.chars().filter(..).count()` | `.chars().filter(..).map(..).collect::<String>()` |
| --- | --- | --- | --- |
| 1 | 14.1 MB | 950 KB | 580 KB |
| 3 | 6.4 MB | 320 KB | 195 KB |
| 8 | 2.7 MB | 120 KB | 73 KB |

Each row counts the UTF-8 validation of the input as one pass, so a module that parses its request is never at zero.
A pass that decodes characters and does a little work per character costs on the order of 50 fuel per input byte, and one that also builds a new string costs on the order of 90.
Non-ASCII text costs more per byte, and a different toolchain or optimisation level will move all of these numbers, so treat them as an order of magnitude and measure your own module.

The `code-block-runner` route accepts request bodies up to 256 KB, about three times what a few such passes can cover under the default.
A module that walks the input more than a couple of times should raise `runtime.limits.fuel` in its manifest rather than expect the default to reach the body limit.
The host caps a manifest at 2,000,000,000 fuel (`MAX_FUEL`), 40 times the default.
`wall_ms` is capped at 10,000 (`MAX_WALL_MS`) and `memory_mb` at 256 (`MAX_MEMORY_MB`); fuel and wall-clock are independent limits and either one ends the run.

Set them higher in the manifest if your module genuinely needs it (Game of Life uses 64 MB / 2 s), but a shared row that rides fan-out is capped well below whatever a module can produce, so enormous output is truncated regardless.

The host also caps how many runs execute at once, across every module (four).
A run that cannot get a slot within a few seconds fails with `the module host is busy; try again in a moment`, so a handful of members using a heavy module cannot stack memory.
Runs the host starts itself (scheduled commands and events) share a separate lane of two, and wait up to a minute for it.
Slot answers have a lane of their own, also of two, and wait only two seconds before showing nothing.
The first run of a version compiles and verifies its artifact; later runs of the same version reuse that work and never read the stored bytes again.

## Host capabilities

A module with no approved capability runs on the import-free ABI and can import nothing from the host.
The host implements seven capabilities (`HOST_CAPABILITIES` in `crates/slimm-server/src/http/module_host.rs`): `kv.store`, `message.post`, `net.fetch`, `schedule`, `events`, `data.store` and `log.read`.
You list the ones you need in the manifest's `capabilities`; an admin approves each one at install.
A run may use a capability only when it is declared in the manifest, approved by an admin for that install, and implemented by the host.
Anything else gets a clean `{ "ok": false, "error": ... }` response, never a trap (`module_runtime/capabilities.rs`).

`kv.store`, `message.post`, `net.fetch`, `data.store` and `log.read` are reached through the single `slim.host_call` import.
`schedule`, `events` and `web.app` are permissions to be run, not calls: they add no import.
`data.store`, `log.read` and `events` are described in [reactive-modules.md](reactive-modules.md).

A module that uses any of them imports `slim.host_call(ptr: i32, len: i32) -> i64`.
You write a UTF-8 JSON request into your memory and pass its pointer and length.
The host writes the JSON response into your memory using your own `alloc` and returns the packed `(out_ptr << 32) | out_len`, the same convention `run` uses.
That `alloc` must not call `slim.host_call` itself: the inner call returns `0`.
A return of `0` means the host refused to answer at all: the deadline had passed, the request was over 128 KiB, or the pointer was outside your memory.
Every request names its capability: `{ "capability": "net.fetch", ... }`.

**Call budgets.**
A run makes at most 128 host calls of any kind, refused ones included.
Inside that, `kv.store` and `data.store` calls share 64, `net.fetch` allows 4 requests and `message.post` 3 posts.
`log.read` has no budget of its own and spends only from the 128.
Plan around the smallest number that applies to what you call; the same table is in [reactive-modules.md](reactive-modules.md#call-budgets).

### `kv.store`

A key-value store private to the module, durable across runs.

```json
{ "capability": "kv.store", "op": "set", "key": "streak", "value": "7" }
{ "capability": "kv.store", "op": "get", "key": "streak" }
{ "capability": "kv.store", "op": "cas", "key": "streak", "expect": "7", "value": "8" }
{ "capability": "kv.store", "op": "delete", "key": "streak" }
{ "capability": "kv.store", "op": "list" }
```

- `cas` stores `value` only if the key holds `expect` right now, and answers `{ "ok": true, "swapped": true|false }`.
  Leave `expect` out to write only when the key is absent.
  Two runs that race on a counter or an index use it so exactly one of them wins; the loser reads again and retries.

- Keys are at most 256 bytes and values 4 KiB.
- A module holds at most 256 entries and 64 KiB (keys plus values), shared by everyone who uses it.
- One run makes at most 64 calls, counted together with its `data.store` calls.
- Uninstalling the module wipes its data; a reinstall or upgrade keeps it.
- The admin sees how much of the allowance a module is using on its Dock screen and can clear it without uninstalling, so a full store is recoverable.

### `message.post`

Posts a message as the person who ran the module, into the channel they ran it from.

```json
{ "capability": "message.post", "content": "Hello" }
```

- The invoker needs view and send permission there, and slow mode and rate limits apply as for any send.
  A command run from a channel the invoker cannot view is refused before the module runs.
- A post made during a member's run reaches `@everyone`, `@here` and roles only when both that member and the module's principal hold `mention_everyone` there, and a `message.send` permission hook is asked about it as for the member's own send.
- A run may attempt three posts, and the host marks the message with your module's installed name (`via_module`), which you can neither choose nor remove, and refuses text that hides characters (bidi overrides, zero-width marks).
- `{{mention:<caller id>}}` in `content` (add-on API 7) is written as a real `@username` mention of the member that id stands for.
  The id is the 64 hex characters of a `caller.id` this module was handed in an earlier run; the host can recognise only those, so a module cannot mention a member it has not been given.
  A well-formed token that is not one of those ids, belongs to another module, names a member who cannot view the channel, or comes after the tenth in the message, is written as the plain words "a member": no name and no mention.
  A malformed token (not exactly 64 hex characters between `{{mention:` and `}}`) stays literal text.
  The usual rules then apply to the mention: `@everyone`, `@here` and roles are never reachable through a token, and Do Not Disturb, mutes and notification settings decide who is notified: a member on Do Not Disturb gets no push, chime or banner for the mention (decision 0136).
  The host puts a space after the name when the next character would read as part of it.
  A member whose username cannot be written as a mention (it ends in `.` or `-`) is written as the name others see for them, with every `@` shown as a full-width `＠` so that name can never read as a mention of someone else.
  The member the token names is still mentioned, because the host mentions exactly the ids the tokens held and nobody the expanded text happens to name.
- Runs started from a code block (`code-block-runner`) get no `message.post`, because the input there is whoever wrote the message, not whoever clicked Run.
- The text a slash command *returns* is posted the same way: the client asks the host to post it, and it carries the same host-written marker.
  A module cannot make its output pass for the member's own words, whether it posts with `message.post` or just prints.
  A run nobody started (a `schedule` tick) posts as the module's own principal and is marked as the module's own.

### `net.fetch`

One HTTP request to a site the manifest names and the admin approved.
There are no raw sockets, no WebSocket, and no redirects are followed.

The manifest names where it may go:

```json
"capabilities": ["net.fetch"],
"network": { "hosts": ["api.open-meteo.com", "geocoding-api.open-meteo.com"] }
```

- `hosts` entries are lowercase `name` or `name:port`.
  A bare name admits only https on port 443, `name:port` admits exactly that port, and plain http needs the port spelled, as `name:80`, so a secret header never leaves unencrypted by accident.
  At most 16 entries.
- `net.fetch` and a non-empty `hosts` come together; one without the other is refused when the manifest is read.
- `"local": true` asks for the second, separate approval described below.

The request:

```json
{
  "capability": "net.fetch",
  "method": "GET",
  "url": "https://api.open-meteo.com/v1/forecast?latitude=52.5&longitude=13.4",
  "headers": { "Accept": "application/json" },
  "body": "optional text"
}
```

- `method` defaults to `GET`; `GET`, `HEAD`, `POST`, `PUT`, `PATCH` and `DELETE` are allowed.
- `url` must be http or https, name an approved host, and carry no `user:password@`.
- At most 16 headers; `Host`, `Content-Length`, `Connection`, `Transfer-Encoding` and `Upgrade` belong to the host and are refused.
- A header value is text, or `{"secret": "<setting key>"}` to have the host fill in a `secret` setting an admin stored, which the module never sees.
  Only a request to an approved host gets it, and an unset secret is refused; see [Secrets](reactive-modules.md#secrets).
- `body` is text, at most 64 KiB.

The response, which is always valid JSON:

```json
{ "ok": true, "status": 200, "content_type": "application/json", "location": null, "body": "...", "truncated": false }
{ "ok": false, "error": "host not approved for this module: example.org" }
```

- A non-2xx status is still `ok: true`; read `status`.
  A 3xx comes back as it is, with `location` set, so you decide whether to follow it by making another call.
- `body` is the response decoded as UTF-8 (invalid bytes are replaced), at most 256 KiB.
  A longer body is cut and `truncated` is `true`.
- `ok: false` means the host refused or the request failed: an unapproved host, a bad request, `net.fetch timed out`, `net.fetch could not connect`, or a refused address.
  The error never carries anything the upstream sent.

Limits:

| limit | value |
| --- | --- |
| requests per run | 4 (refused ones count) |
| request body | 64 KiB |
| response body | 256 KiB |
| request headers | 16 |
| one request | 5 seconds, shorter when the run has less left |
| connect | 3 seconds |

**Time.** A request never outlives the run.
The host gives each one the lesser of 5 seconds and what the run's `wall_ms` has left, minus a short margin, and answers `net.fetch timed out` while your module is still running so you can react.
A request that would start with no time left is not made.
Because one request can take 5 seconds, a module that can call `net.fetch` runs under at least 6 seconds of wall clock even if its manifest says less (the manifest maximum is still 10).
Declare `wall_ms` for what you need on top of that, and keep the number of calls low.

**Addresses.** Only public addresses are reachable.
The host resolves the name itself and refuses the whole request if any address it resolves to is loopback, private, link-local, the cloud metadata address, or otherwise reserved, so a hostname cannot be used to reach inside the host's network.

**Local network.** Some modules talk to a device at home, such as a NAS or a media server.
For that the manifest sets `"local": true` and the admin gives a second, separate approval at install.
That approval lifts only the private network ranges: `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16` and IPv6 `fc00::/7` without Tailscale's `fd7a:115c:a1e0::/48`.
A public IPv6 address in the server's own network needs the approval too.
The operator can name exceptions in `SLIMM_OUTBOUND_ALLOW`, for modules with this approval only.
It never reaches loopback, link-local addresses, the cloud metadata address, the server's own private addresses, or the Docker network the server runs on, so by default a module cannot reach a neighbouring container.
A public address the server holds itself is reachable with the approval unless the operator denies it, so do not count on the slim server being out of a module's reach.

### `schedule`

The host runs a command of yours on a timer, with nobody invoking it.

```json
"capabilities": ["schedule", "message.post"],
"schedules": [{ "command": "digest", "every_minutes": 1440 }]
```

- Each entry names one of the module's own `command` extension points, once.
  At most 8 entries.
- `every_minutes` is between 5 and 10,080 (a week).
  The host checks once a minute, and run times are stored, so a restart does not reset a long interval.
- `schedule` and a `schedules` list come together; one without the other is refused.
- The command runs with empty input and no caller: `caller.id` is the module's own principal, not a person.
- It runs as the module's **own principal**, a bot-style account with no password and no token, whose posts carry the module's name.
  It is managed with the module and never appears in the Bots list, so there is no token to re-issue.
  It may post only in the channel the admin chooses on the module's Dock screen, and nothing runs until they choose one.
  `message.post` from a scheduled run posts as that principal into that channel; to post anywhere else you need a bot.
- A scheduled run is held to the same limits as any run, and the admin's Dock screen shows when it last ran and the error if it failed.
- A disabled module does not run.
  Uninstalling removes the principal and its permission in the channel; its earlier messages stay, still marked as the module's.

`now_ms` in the request tells a scheduled command what time it is, which is what "post once a day" needs: keep the last date you posted in `kv.store` and skip the run if it matches.

### `web.app`

A module may ship one web app: a single self-contained HTML file the app opens full size next to a realtime room (decision [0149](../decisions/0149-module-web-apps.md)).
It is add-on API 8, and an admin approves the capability at install like the others.

```json
"addon_api": 8,
"capabilities": ["web.app"],
"web_app": {
  "title": "Low Poly Arena",
  "permission": "play",
  "max_players": 12,
  "artifact": { "path": "modules/<id>/<version>/app.html", "sha256": "<64 hex>" }
}
```

- `shared_data` is optional. Set it to `true` when the page keeps data members can read of each other, such as a leaderboard; the admin is told at install.
- `title` is at most 40 characters. `permission` is optional and names one of your `permissions[].key`. `max_players` is 1 to 32 and defaults to 16.
- `artifact.path` follows the wasm path's rules, ends in `app.html` and the file is at most 8 MiB. The sha256 pins it like the wasm.
- `web_app` without the capability, or the capability without `web_app`, is refused. The wasm artifact stays required.
- A package file gains an optional `web_artifact` (the page, base64). A manifest with `web_app` is refused without it.
- Changed page bytes mean a changed review digest, and the approval of `web.app` lapses on a new wasm build or when the page, title, permission, `max_players` or `shared_data` change, since each decides who may open the app and how many.

**What the page runs in.**
The page is served at `/web-apps/<id>/<sha256>` with `Content-Security-Policy: sandbox allow-scripts allow-pointer-lock; default-src 'none'; ...`.
It has an opaque origin and may reach nothing but this server's socket: no other fetch, no frames, no forms, no WebRTC, no camera or microphone.
It gets no session token, cookie or user id.
The server keeps one shared copy of each page in memory, dropped when the module is installed again, turned off or removed, and one address may have 8 page bodies open at once (a ninth is answered 429 with `Retry-After`).
The app opens it as `<server><page_path>#t=<ticket>&s=<ws url>&theme=dark|light`, so read the one-use ticket and the socket address from `location.hash`.

**The socket.**
Open the `s` address and send `{"t":"hello","v":1,"ticket":"<t>"}` within 10 seconds.
One address may hold 4 sockets that have not said hello (the deployment, 64); a fifth is refused with a 429 before the upgrade, as is an address with ten recent failed hellos, which are counted apart from `/ws`'s.
Text frames of JSON, at most 4096 bytes.

- Server to page: `welcome` (`you`, `host`, `room`, `max_players`, `peers` with yourself, each `{"id","name","member"}`, `resume`), `join`, `leave`, `host`, `msg` (`from`, `d`), `pong`, then `bye` with a reason and a close.
- Give a returning player their seat back by `member`, never by `name`: `id` is new at every visit and two people may share a name. `member` is the same for one person at every visit and differs in every module, so it also matches the `by` of a shared store entry. A server from before 2026-12-18 does not send it; fall back to the name there, and only when nobody else in the room has it.
- Page to server: `send` with `to` of `all` (everyone else), `host` (the host peer; the host's own `host` send comes back to it) or a peer id, and `d` of any JSON; and `ping`.
- The page has no storage of its own, so the server keeps one JSON value for each member and module, at most 2048 bytes as text. Send `{"t":"load"}` to get `{"t":"saved","d":...}` (null when nothing is kept) and `{"t":"save","d":...}` to replace it (null forgets it), answered with `{"t":"stored","ok":true|false}`. The two share one frame a second with a burst of 10; past that, or when it fails, `ok` is false. An older server answers neither, so carry on when no `saved` comes. Check what comes back like any other input: an older version of your page may have written it.
- For more than one value, or for data other members can read, use the `store` frames: [web-app-storage.md](web-app-storage.md).
- A peer id is random per connection. The host is the peer that has been in the room longest, and the server names a new one with `host` when it leaves.
- A dropped connection keeps its seat for 30 seconds. Send `{"t":"hello","v":1,"resume":"<token>"}` with the newest `resume` to take it back with the same peer id. If it was the host and others are connected, the role moves after 3 seconds; back inside that grace it is still host, later it is a normal peer and the `welcome` names the new host. A lone host that resumes stays host.
- A hidden or minimised page stops running (no animation frames), so a page should send `{"t":"yield"}` when `document.hidden` becomes true and `{"t":"yield","off":true}` when it is visible again. Any page may send it, host or not. While the host has yielded, the role moves to the longest-present connected peer that has not, as soon as there is one, and is announced with `host`. `off` makes the page eligible again without taking the role from a host that is running. A page that resumes while hidden yields again.
- One connection per member per room: a newer one replaces the older (`replaced`).
- Limits: 60 messages a second with a burst of 120 (`too_fast`), 256 queued frames (`too_slow`), a room of `max_players` (`room_full`), 4 seats per member across all rooms and modules (also `room_full`; a dropped seat counts until its 30 seconds are up), 64 rooms per module and 256 seated connections per deployment (a hello past that gets `going_away`).
- `bye` reasons: `bad_ticket`, `room_full`, `too_fast`, `too_slow`, `removed`, `module_off`, `replaced`, `going_away`. Access is checked again every 30 seconds; losing the channel, the permission or the session, or the module being turned off, replaced or removed, closes the connection. A check that fails for a server reason keeps the connection until the next one.

**Saving a picture.**
A page cannot download a file: the sandbox refuses downloads and pop-ups, and that stays.
To let a player keep a drawing it posts the picture to the app, which asks first.
Send `{"type":"slimm:save-picture","name":"collage","png":"<base64 of a PNG>"}` to `window.parent` in a browser tab.
In the desktop app the page is not in a frame, so send the same object as JSON text, with `window.chrome.webview.postMessage(text)` on Windows or `window.webkit.messageHandlers.slimm.postMessage(text)` on Linux.
The app shows its own prompt naming your app and the file, with a preview, Save and Cancel, and writes nothing until Save is pressed.
It answers on the page's `message` event with `{"type":"slimm:saved","result":...}`: first `"asking"` as soon as the prompt is open, then the final `"saved"`, `"cancelled"` or `"unavailable"`.

The app also tells the page when it is hidden or shown, as the page's own document cannot tell: `{"type":"slimm:visible","visible":false}` when the game is out of sight, `{"type":"slimm:visible","visible":true}` when it is back.
A page that hosts a match should treat `false` as `document.hidden` becoming true and hand the match on.
If the game screen closes while the prompt is open, the prompt is closed with it and the page is gone, so no final answer comes.

- The `png` must be a PNG of at most 8 MiB once decoded, whose first chunk is IHDR declaring at most 8192 pixels a side and 40 megapixels, and not zero. The name is cut to a short plain file name ending in `.png`: no path, no leading dot, no control characters, no Windows device names.
- One prompt is open at a time and later requests are ignored until it closes. A page that asks more than 6 times a minute is answered `unavailable`. A request that is not a valid PNG is answered `unavailable` too.
- Phones open the page in the system browser, where there is no parent window and no app: press and hold on the picture already saves it. When `window.parent === window` and no native bridge exists, show that instead of a button that does nothing.
- An app too old to know the message never answers. Wait a few seconds for `asking`; if none comes, say the app may need an update and keep the button usable. After `asking`, wait without a limit for the final word, since the player may be looking at the preview.

**Trust.**
The server relays messages and never reads, stores or runs them, apart from what a page saves or puts in its store.
It is not an authority: a modified page can cheat the other people in its room, which is accepted for games among friends.
Elect the host peer as your authority and treat every `msg` as untrusted input.

### Approval, updates and re-approval

The Dock install screen lists each capability with a switch that starts off, and a module from outside the official registry also needs a tick that says the admin understands what it can do.
Approval is per install, and an update that names no approvals keeps the earlier ones, with these exceptions that need the admin to approve again:

- `message.post`, `net.fetch`, `schedule`, `events`, `data.store` and `log.read` after a **new build** of the wasm.
  A different artifact is different code, so what was approved was the old build.
- `web.app` after a new build of the wasm or a new page.
- `net.fetch` when `network.hosts` changed.
- `schedule` when a scheduled command or its interval changed.
  The update sheet says what moved, such as "now every 5 minutes, was every 1440".

`kv.store` carries over.
A scheduled module whose approval lapsed does not run until it is approved again.
The consent is for the manifest the admin was shown: the install carries a digest of the capabilities, hosts, schedules and artifact it reviewed and is refused if the manifest changed in between.
A module installed before the approval column existed started with none.
Decision [0023](../decisions/0023-mediated-host-capabilities.md) has the reasoning and its 2026-09-29 addendum has the details.
An unknown capability string is still accepted and ignored, so declare only the ones above.

## Publishing a module

Modules are served from a registry: a static site (or repo) with an index and one directory per module.
The reference registry is [slim-addons](https://github.com/Slim-m-org/slim-addons), and its layout is the contract:

```text
index.json                         # the catalogue
modules/<id>/manifest.json         # the module's manifest (latest version)
modules/<id>/<version>/module.wasm # the pinned artifact for each version
```

`index.json` lists every module with just enough to browse:

```json
{
  "schema": 1,
  "modules": [
    { "id": "dice", "name": "Dice", "version": "0.3.0", "summary": "Roll dice notation like 2d20+3.", "ref": "3f9c1c0b1a2d4e5f60718293a4b5c6d7e8f90a1b" }
  ]
}
```

`ref` is optional: a commit sha or tag the version's files are read from.
When it is set, the Dock reads the manifest and the artifact from that fixed commit instead of `main`, so what an admin reviews and what installs are the same bytes even if `main` moves in between.
Without it the Dock reads `main`, and the install is still refused if the manifest changed after the admin reviewed it.

To publish or update a module:

1. Build the wasm and put it at `modules/<id>/<version>/module.wasm`.
2. Compute its SHA-256 and set `artifact.sha256` and `artifact.path` in the manifest.
3. Bump `version` in both `manifest.json` and `index.json`.
4. Serve the registry over HTTPS and point a deployment's Dock at it.

A deployment installs a module by version, and slim records the manifest's extension points **at install time**.
That means changing a manifest in place does not change an installed module - a deployment must upgrade to the new version to pick up new extension points or permissions.
Bumping the version is therefore the deliberate act that offers an upgrade, even when the wasm itself is unchanged.

An installed module never runs a wasm whose SHA-256 does not match its manifest, so re-hosting a tampered artifact under the same version cannot take effect.

## Testing a module

Because a module is a pure `{command, input} -> {ok, output}` function, most of it can be tested as ordinary code in whatever language you wrote it in, before any wasm is involved.
The reference modules keep their logic (parsing, the automaton, the scene builder) in plain functions with unit tests, and keep the ABI `run`/`alloc` shim thin.

`tools/run-module` in slim-addons runs a built module the way slim does, offline.
It simulates the capabilities too:

```bash
# net.fetch, answered from canned responses keyed by URL; the hosts in the file are the approved hosts
run-module --fetch-file fetch.json module.wasm forecast 'berlin'

# message.post is printed instead of sent; --now-ms sets the clock, --tick runs a scheduled command
run-module --now-ms 1760000000000 --tick digest module.wasm
```

It enforces the same limits as the host (four fetches, 64 KiB and 256 KiB bodies, sixteen headers), refuses an unlisted host, and prints each `message.post`.
It does not enforce wall-clock or memory limits, and it never opens a socket.
It does not simulate `data.store`, `log.read`, events or slots; [reactive-modules.md](reactive-modules.md#testing-a-reactive-module) says how to test those.

To test the whole thing end to end, install the built wasm on a dev deployment, grant yourself its permission, and exercise it from chat.
A scene is easiest to iterate on this way, since the interactive loop only exists once the client is painting it.

An operator can turn on a local module source for exactly this.
Set `SLIMM_DEV_MODULE_DIR` to a directory laid out like a registry (`index.json`, `modules/<id>/manifest.json`, the artifact at the path the manifest names) and restart.
The Dock then offers a `dev` source, marked as not verified and local, and installs from the directory without any push or version bump.
Build into the directory, update the manifest's `artifact.sha256`, and install again; an overwritten build installs under the same version.
With the variable unset the source does not exist.
Do not set it on a deployment people depend on.

## Forward compatibility

The contracts here are versioned, and each grows additively (see decision 0022):

- An unknown extension-point kind, an unknown capability, and an unknown scene op are all accepted and ignored rather than rejected, so a module can target a newer client on an older server.
- The manifest envelope (`schema`) and the ABI (`v1`) are the two things a breaking change would bump; everything else grows within them.

Build against the contract, not against a particular client's current rendering, and your module keeps working as slim grows.

### Grid data is not re-strided when cols or rows are clamped

The client clamps `cols` and `rows` to 128, but it does not re-stride `data`.
A 200x200 grid therefore does not render as a cropped 128x128; its cells scatter along a repeating diagonal.
Lay `data` out at the stride you actually declare, and keep both within the clamp.

### An over-ceiling scene is refused, not cut

Plain-text output is truncated at the shared output ceiling with a marker.
A scene is JSON, so it cannot be truncated without becoming unparseable; a scene over the ceiling is refused as a failed run with a message saying so.
