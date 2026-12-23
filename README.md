# Notice! : If somebody uses my example script for Vise please mention me in the description would be very cool :D
# VISE phone app example

A complete, minimal GTA VI phone app written in Luau for VISE (VI Script Extender),
running under the VODKA / larp emulator (build 1.0.2.1).

VIPhoneApp is a VISE plugin that makes creating phone apps easy. It requires VISE
from https://github.com/letilav0/VISE/releases/ - I'd just use the newest version
always. VISE gets new functions every update, so the version also matters
depending on what app you're trying to make. Have fun.

The app is a tile on the iFruit home screen. Pressing it opens a real phone
screen, and the app's own UI is drawn **on the handset in the player's hand** -
not as an overlay floating over the game view.
portwatch-verify-tibxhjgkx6z2
Files:

| File | What it is |
| --- | --- |
| `example_phone_app.luau` | The whole app, one self-contained script |
| `README.md` | This guide |

The example installs as a flat script: copy `example_phone_app.luau` into
`<port>\scripts\` and VISE's script watcher loads it (hot reload included).
Its icon goes in `<port>\scripts\media\example_phone.png` (any 128x128 PNG;
the icon is optional).

---

## Controls

| Input | What it does |
| --- | --- |
| UP / DOWN (d-pad) | Move the row selection |
| LEFT / RIGHT | Change the value of a toggle or choice row |
| ENTER / A | Select the row (run an action, flip a toggle, step a choice) |
| BACKSPACE / B | Back: the phone returns to its home screen, the app closes |

The app also closes by itself when the phone is put away.

---

## How it works

### 1. The tile is a clone of a stock app

```lua
local CLONE_OF = 0xA4FEB6F7 -- the Settings app
phone.app_add(APP_ID, APP_LABEL, icon_key, CLONE_OF)
```

`vise.gameui.phone.app_add` adds a tile to the home grid. Passing a stock app id
as the fourth argument makes the tile open that app's real screen. The phone
thinks it is opening Settings; we use that screen as a host we can draw over.
`app_poll(tile_id)` then reports a launch as a positive number.

The tile can be registered while the phone is closed: VISE keeps it queued and
it lands at the next home grid fill.

### 2. The phone's messages tell us where we are

The phone publishes UI messages on channel `0xC44A10D7`:

```lua
UIEVENTS::EVENTS_UI_IS_PENDING(channel)   -- is there a message?
UIEVENTS::EVENTS_UI_PEEK_MESSAGE(channel, buffer) -- read it
UIEVENTS::EVENTS_UI_POP_MESSAGE(channel)  -- consume it
```

Each message: the kind is a `u32` at byte 0, the argument at byte 8.

| Constant | Value | Meaning |
| --- | --- | --- |
| `MSG_ACTION` | `0xB841988C` | A button/action message |
| `ACTION_OPEN` | `0xE15DE0A1` | Our tile's screen opened |
| `ACTION_CLOSE` | `0xDE4D21CB` | The phone screen closed |
| `ACTION_BACK` | `0x728E4B44` | Back was pressed in our screen |

While our screen is up, every other action message is **popped** (consumed)
so the Settings screen underneath never reacts to it. `BACK` is deliberately
left alone: the phone handles it, goes home, and tells us with `ACTION_BACK`.

### 3. The UI is a render target on the handset

This is the part that makes the UI live on the phone instead of over the game:

```lua
-- find the phone entity in the player's hand
MOBILE::_GET_MOBILE_PHONE_MODEL_FOR_PED(ped)
ENTITY::_GET_ENTITY_ATTACHED_TO_PED_RIGHT_HAND(ped) -- or _LEFT_HAND
ENTITY::GET_ENTITY_MODEL(entity) -- matches the phone model

-- take the screen
GRAPHICS::_ALLOCATE_RENDER_TARGET(690, 1206, 28, false) -- -> target id
HUD::_GET_ENTITY_RENDER_TARGET_ID(phone, 0)             -- the phone's own screen

-- draw into it
HUD::SET_TEXT_RENDER_ID(target)
-- ... paint() ...
HUD::SET_TEXT_RENDER_ID(0)

-- after 3 warm frames, put it on the handset
GRAPHICS::_UPDATE_RENDER_TARGET_ON_ENTITY(phone, 0, target)

-- on close: put the phone's screen back, then free ours
GRAPHICS::_UPDATE_RENDER_TARGET_ON_ENTITY(phone, 0, original)
GRAPHICS::_DEALLOCATE_RENDER_TARGET(target)
```

The phone's screen is 690x1206 pixels, format 28. The target is only swapped
in after a few drawn frames, because an empty target shows the phone's lock
screen instead of our UI. Everything is cleaned up on close and on script
unload.

### 4. Drawing

`require("ui_kit_draw")` loads the UI kit from `scripts/lib/`. It draws through
the game's own script-sprite call, so pieces land in the current render target.
It works in "UI units": 1080 units tall, width from the aspect ratio (about 618
in the phone's portrait screen).

```lua
D.rect(x, y, w, h, { r, g, b, a })
D.round_rect(x, y, w, h, radius, color)
D.text("Hello", x, y, { size = 32, color = color, align = "left", bold = true })
```

Colours are `{ r, g, b, a }` with rgb 0..255 and alpha 0..1. The kit uses the
game's own font and icons when VISE can build its atlas, and its bundled font
otherwise.

### 5. Input

The phone's own navigation would move the hidden Settings screen, so while our
screen is open the script disables its navigation and accept controls with
`PAD::DISABLE_CONTROL_ACTION`. Our rows are driven by the raw pad instead:

```lua
vise.input.just_pressed("UP")        -- keyboard
vise.input.pad_just_pressed("A")     -- controller
```

---

## Code map (`example_phone_app.luau`)

| Section | What to look at |
| --- | --- |
| Settings | App id, label, icon, `CLONE_OF`, the message constants, screen size |
| Small helpers | `log`, and `call` - a native call that never throws |
| Our state | Selection, scroll, stored values, render-target state |
| Rows | The row model (`action` / `toggle` / `choice` / `header` / `info`) and navigation |
| The handset's screen | `find_phone`, `attach`, `detach` - the render target |
| Painting | `paint()` - all of the UI, in UI units |
| `render` | Draw into the target, swap after warm-up |
| Input | Key/pad reads and the control blocking |
| The phone's messages | `phone_tick()` - open/close/back and press swallowing |
| The tile | `add_app()`, `launches()` |
| Tick | The glue: tile, clock, messages, input, render |
| Unload | Restore the phone and free the icon |

---

## Make your own app

1. **Copy** `example_phone_app.luau` to `<port>\scripts\my_app.luau`. Storage is
   kept per file name, so a copy starts fresh.
2. **Change the identity:** `APP_ID` (any unique string), `APP_LABEL` (the tile
   caption), `ICON_PATH`, and the icon picture name in `add_app`.
3. **Edit the rows** in `rebuild()`. Row kinds:

   | kind | Fields | Behaviour |
   | --- | --- | --- |
   | `action` | `label`, `detail?`, `run()` | Runs on A/Enter |
   | `toggle` | `label`, `get()`, `set(value)` | Left/right or A flips |
   | `choice` | `label`, `get()`, `set(delta)` | Left/right or A steps |
   | `header` | `label` | Section title, not selectable |
   | `info` | `label` | Static line, not selectable |

   Call `rebuild()` after a value changes to refresh the row texts.
4. **Draw your screen** in `paint()`. Use `D.width()` / `D.height()` for the
   layout. Everything is ordinary drawing - rows, cards, progress bars, images
   (`D.picture(path)` + `D.image(pic, x, y, w, h)`).
5. **Read game state** in the tick and keep it in locals for `paint()`:

   ```lua
   local ok, health = call("ENTITY::GET_ENTITY_HEALTH", "h->i32", ped)
   ```

   Use canonical names from `sdk\luau\vise.d.luau` and
   `profiles\natives.1.0.2.1.json`; validate with
   `python tools\validate-luau-scripts.py scripts\my_app.luau`.
6. **Multiple screens** are just a state variable:

   ```lua
   local page = "main"
   -- in input_tick: on A, page = if page == "main" then "details" else "main"
   -- in paint: branch on page
   ```
7. **Save things** with `vise.storage.get(key)` / `vise.storage.set(key, value)`
   (JSON values, per script).
8. **Talk to the game UI** with `vise.gameui.notice(kind, title, body, picture, seconds)`.

---

## Troubleshooting

| What you see | Why / fix |
| --- | --- |
| No tile on the home screen | VISE adds at most 8 tiles in total. Open the phone once (the tile lands at the next grid fill). Check the log for `[example phone] tile ...` or `app_add failed`. The icon path must exist relative to `scripts\`. |
| Tile opens a screen but nothing is drawn | The phone is not in the player's hand (`attach` fails), or `D.backend()` is not `"game"` (no native bridge / atlas), or fewer than 3 frames were drawn. Check `UE4SS.log` / the VISE log. |
| The UI floats over the game view | That is the `vise.ui` overlay path. This example draws into the render target instead - don't mix them. |
| Buttons do nothing | The phone's accept control is disabled on purpose; input is read from the raw pad. Check that the app is `in_ours` (open the log lines `back` / `phone closed`). |
| Black screen | `paint()` errored (logged) or the render target was not restored. The unload handler restores it. |
| Presses change the hidden Settings screen | Extend the `NAV` list in `hold_controls()` with the control names the phone reacts to. |
| App keeps drawing after closing | `phone.is_open()` is checked every tick; make sure your own close paths set `in_ours = false`. |

Script limits: the watcher accepts up to 256 KiB per script, 8 tick handlers
and 8 unload handlers per script, and at most 64 scripts.

---

## What to tell an AI

Paste this into any AI chat, with the example script or this README attached:

> Build a VISE phone app for GTA VI 1.0.2.1 (VODKA emulator) in Luau, as one
> script in `<port>\scripts\`. Use the render-target technique: register the
> tile with `vise.gameui.phone.app_add(id, label, icon, 0xA4FEB6F7)`, watch the
> phone's UIEVENTS channel `0xC44A10D7`, and while our screen is open draw into
> a 690x1206 render target (`HUD::SET_TEXT_RENDER_ID` + `require("ui_kit_draw")`)
> and swap it onto the handset with
> `GRAPHICS::_UPDATE_RENDER_TARGET_ON_ENTITY`. Disable the phone's navigation
> controls while open and read input with `vise.input`. The app should:
> <describe your app here - screens, rows, what it shows, what it saves>.
> Keep it self-contained, validate native names against `sdk\luau\vise.d.luau`,
> and do not use the phone-kit / WebView framework.

Tips for good AI results:

- Say **"VISE phone app"**, not "iFruit app" or "phone-kit app" - those are different frameworks.
- Name the game build (1.0.2.1) and where the script goes.
- Describe the screens and every button, and what should persist.
- Attach `example_phone_app.luau` and this README so the AI has the technique.
- Ask it to keep the render-target block intact and only change the rows and `paint()`.
- Ask for the validator run: `python tools\validate-luau-scripts.py <file>`.

---

## API used by the example

From `vise` (see `sdk\luau\vise.d.luau`):

- `vise.on_tick(fn)`, `vise.on_unload(fn)`, `vise.log(text)`, `vise.joaat(text)`
- `vise.storage.get/set`
- `vise.input.just_pressed`, `vise.input.pad_just_pressed`
- `vise.native.call`, `vise.native.handle_valid`
- `vise.gameui.phone.app_add`, `app_poll`, `is_open`, `picture_load`, `picture_release`
- `vise.gameui.notice`, `vise.gameui.available`

Game natives:

- `GRAPHICS::_ALLOCATE_RENDER_TARGET`, `_DEALLOCATE_RENDER_TARGET`, `_UPDATE_RENDER_TARGET_ON_ENTITY`
- `HUD::_GET_ENTITY_RENDER_TARGET_ID`, `SET_TEXT_RENDER_ID`
- `MOBILE::_GET_MOBILE_PHONE_MODEL_FOR_PED`
- `ENTITY::_GET_ENTITY_ATTACHED_TO_PED_RIGHT_HAND` / `_LEFT_HAND`, `GET_ENTITY_MODEL`
- `PLAYER::PLAYER_PED_ID`
- `UIEVENTS::EVENTS_UI_IS_PENDING`, `EVENTS_UI_PEEK_MESSAGE`, `EVENTS_UI_POP_MESSAGE`
- `PAD::DISABLE_CONTROL_ACTION`
- `CLOCK::GET_CLOCK_HOURS`, `GET_CLOCK_MINUTES`
