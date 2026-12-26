# LLM guide: turn the example into your own VISE phone app

You are editing `example_phone_app.luau` (the **baseplate**) into a new app.
**First, ask the user where their port path is** — i.e. the folder containing
the runner exe ("wherever the runner exe is, that folder is the port") — and
wait for their answer. Never assume or default a path. Use that folder as
`<port>` for everything below. This works on every port VISE supports.

One Luau script per app, installed flat at `<port>\scripts\<name>.luau`.
The app's UI must be drawn **on the handset** via a 690×1206 render target —
never as a `vise.ui` screen overlay, never phone-kit/WebView.

**Recommended companion mod:** [More App Slots](https://github.com/grosskeks/More-App-slots/releases)
(`vise-more-tiles.asi` in `<port>\plugins\`) — registry 32 → 64 tiles, stock-clone
collisions removed. Apps built from this example work with or without it.

## Step 1 — clone the baseplate, change ONLY these identity constants

Copy the example file, then replace (keep every other line identical):

| Constant | Example value | Your value |
|---|---|---|
| `APP_ID` | `"example_phone"` | unique base id, e.g. `"my_app"` (retries `_2`, `_3`… handled in code) |
| `APP_LABEL` | `"Example"` | tile caption, e.g. `"My App"` |
| `ICON_PATH` | `"media/example_phone.png"` | `"media/my_app.png"` |
| picture key in `add_app()` | `"example_phone_icon"` | `"<my_app>_icon"` (unique) |
| log prefix in `log()` | `"[example phone] "` | `"[<my_app>] "` |
| `OVERLAY_TOKEN` | `0xE902` | a unique hex token per app (e.g. `0xE9xx`) |
| header text in `paint()` | `"EXAMPLE"` | `string.upper(APP_LABEL)` |
| overlay claim label | `"EXAMPLE"` | `string.upper(APP_ID)`-style unique label |
| notice title in rows | `"Example"` | your `APP_LABEL` |

Storage is per script file name (`vise.storage`), so a copied file starts
fresh — keep storage keys (`counter`, `sound`, `accent`, …) or rename them;
don't share another app's keys.

## Step 2 — give the tile its own icon

1. Create a PNG (128×128 works), save to `<port>\scripts\media\<name>.png`.
2. The code loads it in `add_app()`:
   `gameui.picture_load(ICON_PATH, "<unique_key>")` → `icon_key`
   (pcall-guarded; verify in `vise.log`: `game ui picture: loaded … key=0x…`).
3. `icon_key` is passed as argument 3 of
   `phone.app_add(id, APP_LABEL, icon_key, stock)`; the core stores it in the
   registry entry and the landing code writes it into the grid item.
4. Released on unload via `gameui.picture_release(icon_key)`.
   Missing file ⇒ tile registers with the stock clone's icon (still works).
   Changing the PNG later needs restart/re-register (adopted tiles keep the
   old key).

## Step 3 — edit content: rows (`rebuild()`)

Row kinds: `action` (`label`, `detail?`, `run()`), `toggle` (`label`, `get()`,
`set(v)`), `choice` (`label`, `get()`, `set(delta)`), `header`/`info`
(non-selectable). Navigation/selection logic is already implemented
(`move`/`adjust`/`activate`/`is_selectable`) — don't rewrite it; call
`rebuild()` after value changes to refresh row texts.

## Step 4 — edit content: `paint()`

Draw with `require("ui_kit_draw")` in UI units (~618 wide × 1080 tall):
`D.rect`, `D.rounded_rect`, `D.text(str, x, y, {size, color, align, bold,
face, tracking, max_width})`. Colors are `{r,g,b,a}` (rgb 0–255, alpha 0–255
in the kit calls as in the example). Keep the frame structure (background,
header, accent rule, scrollable row list, footer) and restyle freely.
Multiple screens are just a `page` state variable branched on in `paint()`
and input handling.

## Step 5 — do NOT touch these blocks (proven logic)

- **Stock-screen queue (`pick_clone`, `list_apps`, `label_is_ours`):** reads
  `home_apps()`+`unlocked_apps()`, marks every other custom tile's `id` **and**
  `tile_id` taken (hardcoded apps like OberDriver's Settings clone count),
  picks the first free stock screen in `CLONE_PREFERENCE` order (proven
  `vise_app`-reporting clones first; WhatUp `3729526791`/`3668920656` last —
  they report as stock apps and break detection). **Never save the pick** to
  storage. `CLONE_OF` (nil = queue) is the only override knob.
- **Registration (`add_app`, `find_live_tile`, `remove_stale`):** retries every
  0.1s, immediately on phone-open; at-load fallback stock = queue slot when the
  app list is unreadable (phone closed) so the tile lands on the first fill.
- **Launch detection (`launches`, `phone_tick`, `focus_tick`):**
  - `launches` is **forward-declared before `phone_tick`** — moving it kills
    the tick handler (`attempt to call a nil value at phone_tick`).
  - Keep **both** polls: tick-time `launches() > 0 → open_ours()` (load-bearing
    on some builds the peek poll counts 0 there, log-proven) and the peek poll inside
    `phone_tick` (exact `got == app_id`).
  - Identity by label/slot (`selected_app()` label match, slot learned from
    `home_apps()`, `MSG_FOCUS` arg+byte-4 slot), never by screen id alone
    (clones report stock ids). Clear focus timestamps only when focus moves to
    another tile or the session ends — **not** on stock/native snapshots
    (that breaks reopen). Acceptance window ~3s; a *different* custom tile
    being selected vetoes slot-only acceptance (slots repeat per page).
  - Launch counting is keyed by clone stock id: first app per clone wins
    tick-poll; owners then paint after leaders. Prefer unique clones (§queue).
- **Handset render (`find_phone`, `attach`, `detach`, `render`):** model via
  `h->u64` low-32 compare (+ plain-u32 fallback), 690×1206 format-28 target,
  paint under `SET_TEXT_RENDER_ID`, swap after 3 warm frames, backend guard,
  5-paint-error restore. Never silent-fail.
- **Overlay + controls (`claim_overlay`/`release_overlay`, `hold_controls`,
  `NAV_NAMES`):** `phone.overlay_set(UNIQUE_TOKEN, true, label)` while open,
  release on every exit/unload; disable nav/accept/put-away controls
  (incl. `INPUT_CELLPHONE_CANCEL`, `INPUT_FRONTEND_CANCEL`,
  `INPUT_CELLPHONE_OPTION`) so the phone stays in hand.
- **Messages/back (`phone_tick`, `back_tick` behavior):** UIEVENTS channel
  `0xC44A10D7`; pop other actions while open, **never pop BACK**, layered back
  only — **never** `UIAPPS::_CLOSE_ALL_UIAPPS` (black/stuck handset).
  Close on `phone.is_open() == false`; full cleanup in `vise.on_unload`.
- **Third-person camera** block: keep as-is (cycles modes, geometric verify).

## Step 6 — validate and test

```bat
python <port>\tools\validate-luau-scripts.py <port>\scripts\<name>.luau
```

In-game (full restart after clone/registration changes — registrations persist
across hot-reload): `vise.log` must show `tile … cloning …`, `landing …
landed`, and per press owner-only `phone app opened` + `overlay claimed` +
`handset screen live` (others: `not counted as ours`). Test: press the tile,
back out, **close phone and reopen, press again**, turn a page (Down past the
bottom row) and press a page-2 tile, put the phone away mid-app (must stay up).

Failure signatures: only stock screen opens → a §5 block was altered (launches
scope, tick poll removed, overlay unclaimed, or `find_phone` model compare);
wrong app opens → two apps share one clone and the owner doesn't paint last;
works once then breaks on reopen → focus timestamp cleared on stock/native
snapshot or acceptance window too short; black handset → paint errors or
`_CLOSE_ALL_UIAPPS` used. Captions: one label per stock screen and
`label_show` is unavailable on some builds (log-proven) — identify tiles by icon + header.

Native names must come from `<port>\profiles\natives.1.0.2.1.json`;
check `<port>\sdk\luau\vise.d.luau` for the exact `vise.*` API before using
any function you are unsure about. Never invent hashes.
