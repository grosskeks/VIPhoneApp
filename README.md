VISE App Template by grosskeks (CC BY 4.0).
What does this mean? ⬆️ It means if youre planning on using this mod to create your own,
Then PLEASE CREDIT ME. Something like "App made with VIPhoneApp by Grosskeks" Is really enough.
I dont expect anything more please im new to creating mods and shi.
# VISE phone app example

A complete GTA VI phone app written in Luau for VISE (VI Script Extender),
running on **every port/install VISE supports** (build 1.0.2.1) — VISE
supports every single one, and this works on all of them. Wherever the
runner exe is, that folder is `<port>`; the script goes in `<port>\scripts\`.

**Install (extract-and-run):** merge this folder's `scripts\` tree into
`<port>\scripts\` (overwrite when asked):

```text
scripts\example.luau                the app
scripts\lib\phone_clone_pool.luau   stock-screen allocator (shared by all apps)
scripts\lib\phone_glyphs.luau       font metrics for the drawn text
scripts\media\example.png           tile icon
scripts\media\phone_glyphs.png      font atlas picture
scripts\media\phone_px.png          8x8 sprite tile
```

No other files are needed — example, pool, glyphs, and icon ship together.
Restart the game (or hot-reload by editing the script) and open the phone.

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
| `scripts\example.luau` | The whole app — **the baseplate** (clone it per app) |
| `scripts\lib\phone_clone_pool.luau` | Stock-screen allocator (queue, catalog, claims) |
| `scripts\lib\phone_glyphs.luau` | Font metrics for the in-handset text |
| `scripts\media\example.png` | The example tile icon |
| `scripts\media\phone_glyphs.png` | Font atlas picture |
| `scripts\media\phone_px.png` | 8×8 sprite tile used for all rectangles |
| `logo.png` / `logo_256.png` | Project logos |
| `banner.png` | Project banner (1920×1080) |
| `README.md` | This guide |

Requires the runner's standard libraries, which every VISE install ships:
`vise_helpers`, `vehicle_helpers`, and `apheira_glyphs` is **not** one of them —
the glyph data above (`phone_glyphs.*`) replaces it, so a fresh install only
needs the merge above.

## Make your own app (baseplate rule)

Clone `scripts\example.luau` to `<port>\scripts\<name>.luau` and adapt only:

- **Identity:** `APP_ID`, `APP_LABEL`, the painted title string in `paint()`,
  `ICON_PATH`, and the log prefix (`[<label>]` in `log()`)
- **Content:** rows in `build_rows()`, `paint()` drawing, the info line,
  storage keys (storage is per script file, so keys stay private to your app)

Do **not** rewrite the stock-screen queue (`phone_clone_pool`), launch
detection (`launches`/`phone_tick`/`focus_tick`), the render-target block,
input handling, or the close/back paths — they are the proven
multi-app-safe, reopen-safe logic. Every app shares the one pool instance
per VM through `vise.events` claims; two apps hand-written against the same
stock screen is exactly the bug the pool exists to prevent.

## How the tile gets its icon

1. Put a PNG in `<port>\scripts\media\<name>.png`.
2. `local ICON_PATH = "media/<name>.png"` (relative to `scripts\`).
3. At registration (in tick): `gameui.picture_load(ICON_PATH)` → `icon_key`,
   cached on success (check `vise.log` for
   `game ui picture: loaded … as '<name>' … key=0x…`).
4. The pool passes it to `phone.app_add(name, label, icon_key, stock)` —
   the core stores the key in the registry entry and the landing code writes
   it into the grid item, so your picture shows instead of the stock icon.
5. Missing/unreadable file ⇒ no key ⇒ registration never queues and the tile
   never appears (the retry is silent — check the path first). Changing the
   PNG later needs a restart/re-register; adopted tiles keep their old key.

## Stock-screen queue (how apps share screens safely)

Purpose: stops apps stealing each other's screens (launch counting is keyed
by screen, so without the queue every app grabs the same stock screen and
any tile press opens the same app). Apps line up FIFO in load order, each
takes the first free screen — session-only, never saved — so each tile opens
its own app.

- **Scan:** `phone.home_apps()` + `phone.unlocked_apps()`. Taken = session
  claims + claims broadcast by other scripts + every other custom tile's
  carried stock id (a clone reports back either as `custom=true` or as a
  stock entry carrying a display name — both count; hardcoded apps like
  OberDriver's Settings clone count too).
- **Pick:** first free stock screen in preference order — unlocked
  non-Settings, then locked non-Settings, then Settings last. **Never save
  the pick** — claims live in memory only, synced between scripts by
  `vise.events`, gone on restart, recomputed live every session.
- **Instant at load:** the pool is seeded with the 10 stock screens of this
  build (discovered from the phone's own list, Settings included as last
  resort) plus their label hashes, and scans teach it more — so registration
  happens before the phone is ever opened and the tile lands at the first
  grid fill, no reopen dance. Registration attempts immediately and retries
  every 2 s on failure; there is no fallback stock id in app code.
- Only 10 stock screens exist; apps beyond 10 wait in the queue (or share
  when More Tiles' collision check is removed — the pool still prefers a
  distinct screen per app).
- Hot reload: the pool adopts the still-registered live tile (matched by
  label) instead of registering a duplicate. Uninstall releases the claim
  (`Pool.release`) so another app can take that screen.

## How the name works (every open, first time on)

Three surfaces, all set **before first open**:

1. **Tile/pill label** — `APP_LABEL` passed to `phone.app_add`; the bridge
   names the focused clone's pill with it.
2. **Stock screen title word** — at claim time the app calls
   `vise.gameui.text_override(stock_label_hash, APP_LABEL)` using the pool's
   label map (plus `text_set` for its own hash), and reapplies on every open.
   Overriding only at open time is too late — the screen builds with the
   stock word that first time.
3. **Painted title** — the app's own title text drawn into the handset
   render target, covering the stock screen from its first frame.

## Controls

UP/DOWN move · LEFT/RIGHT change · ENTER/A select · BACKSPACE/B back
(the phone key also acts as back inside an app). The app closes itself when
the phone is put away, and restores the stock screen's render target.

## Validate & test

```bat
python <port>\tools\vise-manage.py validate scripts\<name>.luau
```

In-game (full restart after clone/registry changes): confirm `vise.log`
shows `[stock-pool] … cloned from stock …`, `game ui phone: app add … landed`,
and per press owner-only `opened via event open`, `allocated RT …`,
`handset linked to …`. Press every tile, back out, close/reopen the phone
and press again, reopen several rounds — every cycle should behave
identically.
