# VISE phone app example

A complete GTA VI phone app written in Luau for VISE (VI Script Extender),
running on **every port/install VISE supports** (build 1.0.2.1) — VISE
supports every single one, and this works on all of them. Wherever the
runner exe is, that folder is `<port>`; the script goes in `<port>\scripts\`.

**More Tiles — recommended for more apps:**
[More App Slots](https://github.com/grosskeks/More-App-slots/releases)
(`vise-more-tiles.asi` → `<port>\plugins\`, then restart) — raises the core
registry 32 → 64 tiles and removes the stock-clone collision, so many modded
apps coexist. Apps built from this example work with or without it.

The app is a tile on the iFruit home screen. Pressing it opens a cloned stock
screen that we take over, and the app's own UI is drawn **on the handset in
the player's hand** (690×1206 render target) — never as a screen overlay.

Files:

| File | What it is |
| --- | --- |
| `example.luau` | The whole app, one self-contained script — **the baseplate** |
| `example_phone.png` | The example tile icon (128×128) |
| `logo.png` / `logo_256.png` | Project logos |
| `banner.png` | Project banner (1920×1080) |
| `LLM.md` | Complete "how to edit the example into your own app" guide (for humans and LLMs) |
| `README.md` | This guide |

## Make your own app (baseplate rule)

Clone `example.luau` to `<port>\scripts\<name>.luau` and adapt only:

- **Identity:** `APP_ID`, `APP_LABEL`, `ICON_PATH`, picture key, log prefix,
  overlay token (unique per app)
- **Content:** rows in `rebuild()`, `paint()` drawing, storage keys

Do **not** rewrite the stock-screen queue (`pick_clone`), launch detection
(`launches`/`phone_tick`/`focus_tick`), render-target, input or back-handling
blocks — they are the proven multi-app-safe, reopen-safe logic. Full
customization walkthrough: `LLM.md`.

## How the tile gets its icon

1. Put a PNG (128×128) in `<port>\scripts\media\<name>.png`.
2. `local ICON_PATH = "media/<name>.png"` (relative to `scripts\`).
3. At registration: `gameui.picture_load(ICON_PATH, "<unique_key>")` →
   `icon_key` (check `vise.log` for `game ui picture: loaded … key=0x…`).
4. Pass it to `phone.app_add(id, APP_LABEL, icon_key, stock)` — the core
   stores the key in the registry entry and the landing code writes it into
   the grid item, so your picture shows instead of the stock icon.
5. On unload: `gameui.picture_release(icon_key)`. Missing file ⇒ tile still
   registers with the stock clone's icon. Changing the PNG later needs a
   restart/re-register (adopted tiles keep their old key).

## Stock-screen queue (how apps share screens safely)

Purpose: stops apps stealing each other's screens (launch counting is keyed
by screen, so without the queue every app grabs Settings and any tile press
opens the same app). Apps line up in load order, each skips taken screens
and takes the first free one — session-only, never saved — so each tile
opens its own app; after all 10 screens it wraps around and shares.

- Read `home_apps()` + `unlocked_apps()`; taken = every other custom tile's
  `id` **and** `tile_id` (hardcoded apps like OberDriver's Settings clone
  count as taken).
- Pick the first free stock screen in proven preference order
  (Settings → 444471228 → 9722584 → … → WhatUp last). **Never save the pick** —
  recomputed live every registration, gone on restart, and **instant at
  load**: registration attempts immediately and retries every 0.1s -- it
  never waits for the phone to be opened (no fallback stock, ever; when the
  list is unreadable the taken set is empty and the first preference is
  taken, with the landing attempt re-checked live).
- Only 10 stock screens exist; apps beyond 10 share (first per clone wins
  tick-poll presses, correct owner paints after it).

## Controls

UP/DOWN move · LEFT/RIGHT change · ENTER/A select · BACKSPACE/B back
(phone key acts as back inside an app). The app closes itself when the phone
is put away.

## Validate & test

```bat
python <port>\tools\validate-luau-scripts.py <port>\scripts\<name>.luau
```

In-game (full restart after clone/registry changes): confirm `vise.log`
shows `tile … cloning …`, `landed`, `multipage active`, and per press
owner-only `phone app opened` + `overlay claimed` + `handset screen live`.
Press every tile, back out, close/reopen the phone and press again, turn a
page and press a page-2 tile.

See `LLM.md` for the complete editing guide and troubleshooting signatures.
