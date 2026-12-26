-- Example phone app for VISE (GTA VI 1.0.2.1) -- queue + launch-proven logic, see vise-phone-app skill
-- ===========================================
--
-- A complete, minimal example of an app that lives ON the in-game phone:
-- a tile on the iFruit home screen, a real phone screen when you press it,
-- and a UI of our own drawn on the handset in the player's hand.
--
-- How it works
-- ------------
-- 1. vise.gameui.phone.app_add registers a tile. Passing a stock app id makes
--    the phone open a real screen for our tile instead of doing nothing - the
--    stock screen is the "host" we take over. The id is ours, the screen is a
--    clone. The stock app is picked automatically: the first one no other
--    modded tile already uses, so two mods do not fight over one screen.
-- 2. The phone reports what happens on its UIEVENTS channel: our screen
--    opened, a button was pressed, back was pressed, the phone closed. We peek
--    those messages, swallow the presses meant for the stock screen, and use
--    back/close to know when our app goes away.
-- 3. While the screen is up we allocate a 690x1206 render target, draw into it
--    with HUD::SET_TEXT_RENDER_ID + ui_kit_draw, and put it on the handset with
--    GRAPHICS::_UPDATE_RENDER_TARGET_ON_ENTITY. That is why the UI moves with
--    the phone instead of floating over the game view. On close the phone's
--    own screen is restored and the target is freed.
-- 4. The phone's navigation controls are disabled while we are open, so the
--    d-pad drives our rows (read with vise.input) and not the stock screen.
--    B / Backspace is left alone: the phone handles it and we get ACTION_BACK.
--
-- Controls: UP/DOWN move, LEFT/RIGHT change, A/Enter select, B/Backspace back.
--
-- Copy this file into <port>\scripts\ and it loads on its own. Edit the rows,
-- the colours or the paint() function to make it your app.

local D = require("ui_kit_draw") -- VISE SDK helper: draws into the game's frame

local N = vise.native
local gameui = vise.gameui
local phone = if type(gameui) == "table" and type(gameui.phone) == "table" then gameui.phone else nil

-- ---------------------------------------------------------------------------
-- Settings
-- ---------------------------------------------------------------------------

local APP_ID = "example_phone" -- original id
local APP_LABEL = "Example" -- the name under the tile
local ICON_PATH = "media/example_phone.png" -- relative to the scripts folder
-- nil: pick the first stock app no other modded tile uses (recommended).
-- A number forces that stock screen (0xA4FEB6F7 is Settings).
local CLONE_OF = nil -- nil: clone Settings (default); set to any stock id to override
-- Used only when the phone list is not readable yet (phone closed):
-- the first stock screen from the home dump. Lets the tile register
-- at load so it lands on the first grid fill. Never saved to storage.
local FALLBACK_STOCK = 2768156407 -- queue slot 1 -- at-load placeholder ONLY, and ANY stock id works here (Settings is just the default). Runtime pick_clone() chooses a free stock screen; CLONE_OF (below) overrides all of it if a dev picks a specific stock screen.

-- the phone's UI event channel and message ids (1.0.2.1)
local CHANNEL = 0xC44A10D7
local MSG_ACTION = 0xB841988C
local ACTION_OPEN = 0xE15DE0A1
local ACTION_CLOSE = 0xDE4D21CB
local ACTION_BACK = 0x728E4B44
local MSG_FOCUS = 0x984750E7

-- the handset's screen is 690x1206; format 28 is what the phone uses
local W, H, RT_FORMAT = 690, 1206, 28
local WARM = 3 -- frames drawn into a new target before it goes on the handset

-- ---------------------------------------------------------------------------
-- Small helpers
-- ---------------------------------------------------------------------------

local function log(text)
    vise.log("[example phone] " .. text)
end

-- Native call that never throws: logs a failure once and keeps the tick alive.
local failures = {}
local function call(name, sig, ...)
    local res = table.pack(pcall(N.call, name, sig, ...))
    if not res[1] then
        local key = name .. ": " .. tostring(res[2])
        if not failures[key] then
            failures[key] = true
            log(key)
        end
    end
    return table.unpack(res, 1, res.n)
end

-- ---------------------------------------------------------------------------
-- Our state
-- ---------------------------------------------------------------------------

local clock = 0
local app_id = nil -- the tile's id, once the phone accepts it
local icon_key = nil
local next_add = 0
local phone_was_open = false
local waited_for_list = false
local in_ours = false -- our screen is the one on the phone
local sel = 2 -- the selected row
local scroll = 0
local status = "Ready"

-- values that survive a script reload
local counter = tonumber(vise.storage.get("counter")) or 0
local sound = vise.storage.get("sound") ~= false
local accent = math.clamp(tonumber(vise.storage.get("accent")) or 1, 1, 4)

local game_hour, game_minute = 12, 0

-- the render target on the handset
local rt = { id = -1, was = -1, entity = nil, linked = false, drawn = 0 }

-- ---------------------------------------------------------------------------
-- Rows - the example content
-- ---------------------------------------------------------------------------
-- kind "action":  label, detail, run()
-- kind "toggle":  label, get(), set(value)
-- kind "choice":  label, get(), set(delta)
-- kind "header":  label (not selectable)
-- kind "info":    label (not selectable)

local ACCENTS = {
    { name = "Pink", color = { 245, 71, 140, 255 } },
    { name = "Violet", color = { 140, 92, 246, 255 } },
    { name = "Mint", color = { 51, 211, 153, 255 } },
    { name = "Amber", color = { 250, 191, 36, 255 } },
}

local rows = {}

local function rebuild()
    rows = {
        { kind = "header", label = "TRY THESE" },
        {
            kind = "action",
            label = "Show a notice",
            detail = "tip",
            run = function()
                if gameui == nil or not gameui.available() then
                    status = "Game UI unavailable"
                    return
                end
                local ok = gameui.notice("tip", "Example", "Hello from your phone app!", nil, 4)
                status = if ok then "Notice sent" else "Notice refused"
            end,
        },
        {
            kind = "action",
            label = "Count up",
            detail = tostring(counter),
            run = function()
                counter += 1
                vise.storage.set("counter", counter)
                status = "Counter: " .. counter
                rebuild()
            end,
        },
        {
            kind = "toggle",
            label = "A toggle",
            get = function()
                return sound
            end,
            set = function(value)
                sound = value
                vise.storage.set("sound", value)
                status = "Toggle " .. (if value then "on" else "off")
                rebuild()
            end,
        },
        {
            kind = "choice",
            label = "An accent",
            get = function()
                return ACCENTS[accent].name
            end,
            set = function(delta)
                accent = ((accent - 1 + delta) % #ACCENTS) + 1
                vise.storage.set("accent", accent)
                status = "Accent: " .. ACCENTS[accent].name
                rebuild()
            end,
        },
        { kind = "header", label = "ABOUT" },
        { kind = "info", label = "An example VISE phone app" },
        { kind = "info", label = "Edit this script to make it yours" },
    }
end
rebuild()

local function is_selectable(row)
    return row.kind ~= "header" and row.kind ~= "info"
end

local function move(delta)
    local count = #rows
    if count == 0 then
        return
    end
    local index = sel
    for _ = 1, count do
        index = ((index - 1 + delta) % count) + 1
        if is_selectable(rows[index]) then
            sel = index
            return
        end
    end
end

local function adjust(delta)
    local row = rows[sel]
    if row == nil then
        return
    end
    if row.kind == "toggle" then
        row.set(not row.get())
    elseif row.kind == "choice" then
        row.set(delta)
    end
end

local function activate()
    local row = rows[sel]
    if row == nil then
        return
    end
    if row.kind == "action" then
        row.run()
    elseif row.kind == "toggle" or row.kind == "choice" then
        adjust(1)
    end
end

-- ---------------------------------------------------------------------------
-- The handset's screen
-- ---------------------------------------------------------------------------

-- The phone entity in the player's hand (right or left hand, same model).
-- The low 32 bits of a model hash (entities return u64 hex strings).
local function model_low32(model)
    if type(model) == "number" then
        return model % 0x100000000
    end
    if type(model) ~= "string" then
        return 0
    end
    local h = string.match(model, "0x(%x+)") or string.match(model, "(%x+)$")
    if h == nil then
        return 0
    end
    return tonumber(string.sub(h, -8), 16) or 0
end

local function find_phone()
    local okp, ped = call("PLAYER::PLAYER_PED_ID", "->h")
    if not okp or type(ped) ~= "string" then
        return nil
    end
    local okm, model = call("MOBILE::_GET_MOBILE_PHONE_MODEL_FOR_PED", "h->u32", ped)
    if not okm or type(model) ~= "number" then
        return nil
    end
    for _, name in
        {
            "ENTITY::_GET_ENTITY_ATTACHED_TO_PED_RIGHT_HAND",
            "ENTITY::_GET_ENTITY_ATTACHED_TO_PED_LEFT_HAND",
        }
    do
        local ok, entity = call(name, "h->h", ped)
        if ok and type(entity) == "string" and N.handle_valid(entity) then
            local ok2, m = call("ENTITY::GET_ENTITY_MODEL", "h->u64", entity)
            if ok2 and model_low32(m) == model then
                return entity
            end
            -- OberDriver reads the model as plain u32 and compares directly;
            -- accept that form too, whichever this host build returns.
            local ok3, m32 = call("ENTITY::GET_ENTITY_MODEL", "h->u32", entity)
            if ok3 and m32 == model then
                return entity
            end
        end
    end
    return nil
end

-- Give the phone its own screen back and free ours.
local function detach()
    if rt.id >= 0 then
        if rt.linked and rt.entity ~= nil and N.handle_valid(rt.entity) and rt.was >= 0 then
            -- The return value is a constant stub; the screen swap is the side effect we keep.
            call("GRAPHICS::_UPDATE_RENDER_TARGET_ON_ENTITY", "h,i32,i32->i32", rt.entity, 0, rt.was) -- vise-validate: ignore
        end
        call("GRAPHICS::_DEALLOCATE_RENDER_TARGET", "i32->", rt.id)
    end
    rt = { id = -1, was = -1, entity = nil, linked = false, drawn = 0 }
end

-- Allocate our target and remember the phone's own.
local function attach()
    local entity = find_phone()
    if entity == nil then
        return false
    end
    if rt.entity ~= nil and rt.entity ~= entity then
        detach()
    end
    if rt.id < 0 then
        local ok, id = call("GRAPHICS::_ALLOCATE_RENDER_TARGET", "i32,i32,i32,b->i32", W, H, RT_FORMAT, false)
        if not ok or type(id) ~= "number" or id < 0 then
            return false
        end
        rt.id, rt.entity, rt.linked, rt.drawn = id, entity, false, 0
        local okw, was = call("HUD::_GET_ENTITY_RENDER_TARGET_ID", "h,i32->i32", entity, 0)
        rt.was = if okw and type(was) == "number" then was else -1
    end
    return true
end

-- ---------------------------------------------------------------------------
-- Painting - our UI, in the 690x1206 target
-- ---------------------------------------------------------------------------
-- ui_kit_draw works in "UI units": 1080 units tall, width by aspect ratio
-- (about 618 here). Colours are { r, g, b, a } with rgb 0..255 and a 0..1.

local WHITE = { 244, 244, 245, 255 }
local MUTED = { 154, 154, 163, 255 }
local DIM = { 106, 106, 115, 255 }
local BG = { 11, 11, 13, 255 }
local CARD = { 26, 26, 29, 255 }
local CARD_SEL = { 38, 38, 45, 255 }

local function paint()
    local w = D.width()
    local h = D.height()
    local accent_c = ACCENTS[accent].color

    -- background, status line and header
    D.rect(0, 0, w, h, BG)
    D.text(string.format("%02d:%02d", game_hour, game_minute), 32, 26, { size = 26, color = MUTED })
    D.text("VISE", w - 32, 26, { size = 26, color = MUTED, align = "right" })
    D.text("EXAMPLE", 32, 84, { size = 54, color = WHITE, face = "condensed" })
    D.text(status, 32, 148, { size = 24, color = MUTED, max_width = w - 64 })
    D.rect(0, 192, w, 3, accent_c)

    -- the row list, scrolled to keep the selection visible
    local row_h, row_gap = 92, 14
    local list_y = 224
    local list_bottom = h - 64
    local visible = math.max(1, math.floor((list_bottom - list_y + row_gap) / (row_h + row_gap)))
    if sel <= scroll then
        scroll = sel - 1
    elseif sel > scroll + visible then
        scroll = sel - visible
    end

    local y = list_y
    for i = scroll + 1, math.min(#rows, scroll + visible) do
        local row = rows[i]
        local selected = i == sel
        if row.kind == "header" then
            D.text(string.upper(row.label), 36, y + 18, { size = 22, color = accent_c, tracking = 2 })
        elseif row.kind == "info" then
            D.text(row.label, 36, y + 30, { size = 24, color = DIM })
        else
            D.round_rect(28, y, w - 56, row_h, 22, if selected then CARD_SEL else CARD)
            if selected then
                D.round_rect(28, y + 24, 5, row_h - 48, 3, accent_c)
            end
            D.text(row.label, 56, y + 31, { size = 32, color = WHITE, bold = selected })
            local right = row.detail
            if row.kind == "toggle" then
                right = if row.get() then "ON" else "OFF"
            elseif row.kind == "choice" then
                right = "< " .. row.get() .. " >"
            end
            if right ~= nil and right ~= "" then
                local color = if row.kind == "toggle" and row.get() then accent_c else MUTED
                D.text(right, w - 52, y + 34, { size = 26, color = color, align = "right" })
            end
        end
        y += row_h + row_gap
    end

    D.text("A select   B back", 32, h - 44, { size = 22, color = DIM })
end

-- Draw one frame into the target and put it on the handset once it is warm.
-- Claim overlay occupancy of the phone home screen while our app is up
-- (phone.overlay_set, the CAMS pattern): without it, a cloned stock
-- screen that draws natively (Messages) keeps painting over our render
-- target and the stock app appears instead of our UI.
local OVERLAY_TOKEN = 0xE902
local overlay_on = false

local function claim_overlay()
    if overlay_on or phone == nil or phone.overlay_set == nil then
        return
    end
    local ok, done = pcall(phone.overlay_set, OVERLAY_TOKEN, true, "EXAMPLE")
    if ok and done then
        overlay_on = true
        log("overlay claimed")
    end
end

local function release_overlay()
    if not overlay_on or phone == nil or phone.overlay_set == nil then
        return
    end
    pcall(phone.overlay_set, 0, false)
    overlay_on = false
end

local function render(dt)
    if not in_ours then
        detach()
        return
    end
    if not attach() then
        if not rt.attach_warned then
            rt.attach_warned = true
            log("render: attach failed - phone entity not found in hand (find_phone)")
        end
        return
    end
    D.begin_frame(dt)
    if D.backend() ~= "game" then
        -- Never silent: without the game backend nothing lands in the render
        -- target and the borrowed Settings screen is all that shows.
        if not rt.backend_warned then
            rt.backend_warned = true
            log("render: ui_kit backend=" .. tostring(D.backend()) .. " - handset needs 'game' (see ui_kit atlas lines above)")
        end
        D.end_frame()
        return
    end
    local ow, oh = D.width(), D.height()
    D.set_screen(W, H)
    call("HUD::SET_TEXT_RENDER_ID", "i32->", rt.id)
    local ok, err = pcall(paint)
    call("HUD::SET_TEXT_RENDER_ID", "i32->", 0)
    D.set_screen(ow, oh)
    D.end_frame()
    if not ok then
        log("paint: " .. tostring(err))
        -- a screen we cannot paint must not stay black on the handset
        rt.faults = (rt.faults or 0) + 1
        if rt.faults >= 5 then
            log("paint keeps failing: restoring the phone screen")
            in_ours = false
            detach()
        end
        return
    end
    rt.faults = 0
    rt.drawn += 1
    if not rt.linked and rt.drawn >= WARM then
        -- The return value is a constant stub; the screen swap is the side effect we keep.
        call("GRAPHICS::_UPDATE_RENDER_TARGET_ON_ENTITY", "h,i32,i32->i32", rt.entity, 0, rt.id) -- vise-validate: ignore
        rt.linked = true
        log("handset screen live (render target on the phone)")
    end
end

-- ---------------------------------------------------------------------------
-- Input
-- ---------------------------------------------------------------------------

local function pressed(name)
    local ok, down = pcall(vise.input.just_pressed, name)
    return ok and down == true
end

local function pad(name)
    local ok, down = pcall(vise.input.pad_just_pressed, name)
    return ok and down == true
end

local NAV_NAMES = {
    "INPUT_FRONTEND_NAV_UP",
    "INPUT_FRONTEND_NAV_DOWN",
    "INPUT_FRONTEND_NAV_LEFT",
    "INPUT_FRONTEND_NAV_RIGHT",
    "INPUT_FRONTEND_UP",
    "INPUT_FRONTEND_DOWN",
    "INPUT_FRONTEND_LEFT",
    "INPUT_FRONTEND_RIGHT",
    "INPUT_GAME_MENU_UP",
    "INPUT_GAME_MENU_DOWN",
    "INPUT_GAME_MENU_LEFT",
    "INPUT_GAME_MENU_RIGHT",
    "INPUT_CELLPHONE_UP",
    "INPUT_CELLPHONE_DOWN",
    "INPUT_CELLPHONE_LEFT",
    "INPUT_CELLPHONE_RIGHT",
    "INPUT_CELLPHONE_SCROLL_FORWARD",
    "INPUT_CELLPHONE_SCROLL_BACKWARD",
    "INPUT_CELLPHONE_CANCEL",
    "INPUT_FRONTEND_CANCEL",
    "INPUT_CELLPHONE_OPTION",
}
local NAV = {}
for _, name in NAV_NAMES do
    table.insert(NAV, vise.joaat(name))
end
local ACCEPT = { vise.joaat("INPUT_GAME_MENU_ACCEPT"), vise.joaat("INPUT_FRONTEND_ACCEPT") }

-- The borrowed screen reacts to the same buttons: keep them from it.
local function hold_controls()
    for _, control in NAV do
        call("PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, control, true)
    end
    for _, control in ACCEPT do
        call("PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, control, true)
    end
end

local function input_tick()
    if pressed("UP") or pad("DPAD_UP") then
        move(-1)
    elseif pressed("DOWN") or pad("DPAD_DOWN") then
        move(1)
    elseif pressed("LEFT") or pad("DPAD_LEFT") then
        adjust(-1)
    elseif pressed("RIGHT") or pad("DPAD_RIGHT") then
        adjust(1)
    elseif pressed("ENTER") or pad("A") then
        activate()
    end
end

-- ---------------------------------------------------------------------------
-- The phone's messages
-- ---------------------------------------------------------------------------

local launches -- defined below; forward-declared so phone_tick can poll it
-- (LMAO/OberDriver pattern: launches() must be in scope inside phone_tick.
-- A `local function launches` defined after phone_tick is out of scope there;
-- the call hit the nil global, VISE stopped the tick handler, in_ours never
-- became true, and the cloned Settings screen stayed on the handset.
-- Log proof on apheira/cams/example/snake: "attempt to call a nil value at
-- phone_tick" on the first open.)

-- Open detection (OberDriver pattern, hardened in lmao_phone.luau): VISE only
-- counts a launch while the home takes input at the peek, so app_poll can miss
-- a press. Trust recent focus on our tile as well (screen_state every tick,
-- matched by slot and by label via selected_app - cloned tiles report the
-- STOCK id in every id field, never our LAP id or our label).
local FOCUS_KEPT = 1.5
local focus_ours_at = nil
local focus_now_ours = false -- did the LATEST focus_tick snapshot match our tile?
local focus_seen = "not asked"
local our_slot = nil -- our tile's grid slot, learned from home_apps() by label
local clone_stock = nil -- stock screen id WE cloned (any stock app; set in add_app)
local adopted_clone_stock = nil
local next_slot_try = 0
local stock_label_hash = nil
local CAPTION_ALT = 0x32045BA0 -- borrowed existing game label for caption swap
local selected_seen = "not asked"
local selected_now_ours = false
local selected_other_custom = false
-- Our tile's label hashes, computed once: cloned tiles report the STOCK id
-- in every id field, but never another app's label. Label matching is the
-- portable identity (works at any grid slot, on any install).
local LBL_A = vise.joaat(APP_LABEL)
local LBL_B = vise.joaat(string.lower(APP_LABEL))

local function entry_is_ours(a)
    return type(a) == "table"
        and (a.id == app_id or a.tile_id == app_id
            or a.display_name == APP_LABEL
            or a.label_hash == LBL_A or a.label_hash == LBL_B)
end

local function focus_tick()
    if app_id == nil or phone == nil or phone.screen_state == nil then
        return
    end
    local ok, s = pcall(phone.screen_state)
    if not ok or type(s) ~= "table" then
        return
    end
    focus_seen = string.format("%s app=%s tile=%s slot=%s", tostring(s.focused_app_kind),
        tostring(s.focused_app_id), tostring(s.focused_tile_id), tostring(s.focused_slot))
    -- Learn our grid slot (throttled): at ACTION_OPEN the snapshot reports
    -- kind=stock_app with app=tile=the CLONED stock app's id, so id matching
    -- can never fire for a cloned tile - but focused_slot stays our slot.
    if phone.home_apps ~= nil and clock >= next_slot_try then
        next_slot_try = clock + 2
        local okh, list = pcall(phone.home_apps)
        if okh and type(list) == "table" then
            for _, a in ipairs(list) do
                if entry_is_ours(a) then
                    if type(a.slot) == "number" and our_slot ~= a.slot then
                        our_slot = a.slot
                        log("our tile slot=" .. tostring(our_slot))
                    end
                end
            end
            -- Caption force: swap the CLONED STOCK label's displayed words
            -- to an alt label carrying our name (OberDriver label_show
            -- pattern, on the real stock label hash - entry hashes are
            -- synthetic and return unavailable). Hash learned nonzero only:
            -- mid-fill entries can carry label_hash=0.
            if true then
                for _, a in ipairs(list) do
                    if type(a) == "table" and not a.custom
                        and a.id == clone_stock
                        and type(a.label_hash) == "number" and a.label_hash ~= 0 then
                        stock_label_hash = a.label_hash
                    end
                end
                if stock_label_hash ~= nil and APP_ID == "example_phone" then
                    local buf = buffer.create(#APP_LABEL + 1)
                    buffer.writestring(buf, 0, APP_LABEL)
                    local okS, shownS = pcall(vise.native.call, "VISE::_SET_TEXT_LABEL", "u32,buf->b", CAPTION_ALT, buf)
                    local okW, doneW, errW = pcall(phone.label_watch, stock_label_hash, true)
                    local okS2, doneS2, errS2 = pcall(phone.label_show, stock_label_hash, CAPTION_ALT)
                    log("caption force: stock=" .. tostring(stock_label_hash)
                        .. " altwords=" .. tostring(shownS) .. " watch=" .. tostring(doneW)
                        .. " show=" .. tostring(doneS2) .. "/" .. tostring(errS2))
                end
            end
        end
    end
    local slot_ours = our_slot ~= nil and s.focused_slot == our_slot
    -- Accept id match, slot match, or selected_app() agreeing as "our tile
    -- had focus". Do not clear the timestamp on a vise_app id mismatch:
    -- that is exactly the opened-screen state, and clearing it lost the
    -- race every time. focus_now_ours tracks THIS snapshot: ACTION_OPEN
    -- acceptance uses it, not just timestamp age - a stale timestamp from
    -- navigating PAST our tile falsely claims the next app's open, holds
    -- the overlay, and then every real open is rejected (stock screen).
    focus_now_ours = slot_ours
        or (s.focused_app_kind == "vise_app"
            and (s.focused_app_id == app_id or s.focused_tile_id == app_id))
        or (clone_stock ~= nil and s.focused_app_id == clone_stock and slot_ours)
    if focus_now_ours then
        focus_ours_at = clock
    end
    if phone.selected_app ~= nil then
        local ok2, sel = pcall(phone.selected_app)
        if ok2 and type(sel) == "table" then
            selected_seen = string.format("id=%s tile=%s name=%s slot=%s", tostring(sel.id),
                tostring(sel.tile_id), tostring(sel.display_name), tostring(sel.slot))
            selected_now_ours = entry_is_ours(sel)
            selected_other_custom = sel.custom == true and not selected_now_ours
            if selected_now_ours then
                focus_now_ours = true
                focus_ours_at = clock
                if type(sel.slot) == "number" and our_slot ~= sel.slot then
                    our_slot = sel.slot
                end
            end
        end
    end
    -- Self-heal: we hold a session but the snapshot shows ANOTHER app's
    -- screen (stock kind, different slot). That claim is stale or false
    -- (e.g. another app's error poisoned the overlay/focus) - drop it
    -- quietly so the next open starts clean. No extra API calls: reuses
    -- this tick's snapshot, so it costs ~nothing when nothing is wrong.
    if in_ours and not focus_now_ours and our_slot ~= nil
        and type(s.focused_slot) == "number" and s.focused_slot >= 0
        and s.focused_slot ~= our_slot and s.focused_app_kind == "stock_app" then
        in_ours = false
        focus_ours_at = nil
        focus_now_ours = false
        log("self-heal: session dropped, another app has focus (slot=" .. tostring(s.focused_slot) .. ")")
    end
end

local function open_ours()
    in_ours = true
    status = "Opened from the home screen"
end

local function phone_tick()
    local okp, pending = call("UIEVENTS::EVENTS_UI_IS_PENDING", "u32->b", CHANNEL)
    if not okp or not pending then
        return
    end
    -- OberDriver pattern (ober_app phone_tick): poll the launch count here, at
    -- the peek itself - VISE only counts a launch while the home takes input
    -- at the peek, so a poll in the tick (after this) often misses it.
    local counted = launches()
    if counted > 0 then
        log("phone app: " .. counted .. " launch(es) counted at the peek")
    end
    local msg = buffer.create(128)
    local ok, got = call("UIEVENTS::EVENTS_UI_PEEK_MESSAGE", "u32,buf->b", CHANNEL, msg)
    if not ok or not got then
        return
    end
    local kind = buffer.readu32(msg, 0)
    local arg = buffer.readu32(msg, 8)
    if kind == MSG_FOCUS then
        -- grid focus on a tile (arg ~= 0): our screen is gone.
        -- arg is the focused tile's id, byte 4 its slot: record either
        -- signal before the open lands (cloned tiles report the stock id).
        if arg ~= 0 and arg == app_id then
            focus_ours_at = clock
        end
        if arg ~= 0 and our_slot ~= nil and buffer.readu32(msg, 4) == our_slot then
            focus_ours_at = clock
            focus_now_ours = true
        end
        -- Focus moved to a DIFFERENT tile: drop our timestamp at once, or a
        -- press on that tile within the window falsely opens our app.
        if arg ~= 0 and arg ~= app_id
            and not (our_slot ~= nil and buffer.readu32(msg, 4) == our_slot) then
            focus_ours_at = nil
            focus_now_ours = false
        end
        if arg ~= 0 and in_ours then
            in_ours = false
            focus_ours_at = nil
            focus_now_ours = false
        end
        return
    end
    if kind ~= MSG_ACTION then
        return
    end
    if arg == ACTION_OPEN and not in_ours then
        local ours_ago = if focus_ours_at ~= nil then clock - focus_ours_at else math.huge
        -- Accept on the peek count, on CURRENT focus, or on a very recent
        -- focus (message-backlog race). A merely recent timestamp from
        -- navigating past our tile must NOT claim another app's open.
        local accept_ours = counted > 0 or selected_now_ours or focus_now_ours or ours_ago <= 3.0
        if selected_other_custom and not selected_now_ours and counted == 0 then
            accept_ours = false
        end
        if not accept_ours then
            log("phone: app opened, not counted as ours (counted=" .. counted
                .. " ours_ago=" .. tostring(ours_ago) .. " focus: " .. focus_seen
                .. " selected: " .. selected_seen .. " slot=" .. tostring(our_slot) .. ")")
            return
        end
        if counted == 0 then
            log("phone app: counted no launch, focus was on our tile " .. tostring(ours_ago) .. " s ago (" .. focus_seen .. ")")
        end
        open_ours()
        log("phone app opened")
        return
    end
    if arg == ACTION_CLOSE or arg == ACTION_BACK then
        if in_ours then
            log(if arg == ACTION_BACK then "back" else "phone closed")
            in_ours = false
            focus_ours_at = nil
            focus_now_ours = false
        end
    elseif in_ours and arg ~= ACTION_OPEN then
        -- A press in our screen: taken from the queue so the stock screen does not act on it.
        call("UIEVENTS::EVENTS_UI_POP_MESSAGE", "u32->", CHANNEL)
    end
end

-- ---------------------------------------------------------------------------
-- The tile
-- ---------------------------------------------------------------------------

-- ---- picking the stock app screen to clone --------------------------------
-- A tile cloned from a stock app reports that stock app's id in the phone's
-- app list, so a stock id that also shows up as a custom tile is already used
-- by another mod. The first free stock app is taken. The pick is never
-- saved: our own tile is recognised by its label on reload instead.

local function label_is_ours(a)
    local want = { vise.joaat(APP_LABEL), vise.joaat(string.lower(APP_LABEL)) }
    return a.display_name == APP_LABEL or a.label_hash == want[1] or a.label_hash == want[2]
end

-- No saved clone: always pick a fresh free stock screen at runtime,
-- so this app stays compatible with any other mod's tile.

-- Stock screens another mod is known to claim: prefer anything else, but use
-- one if it is all that is left.
local AVOID = { [0xA4FEB6F7] = true } -- Settings (last-resort in first_free)
local CLONE_PREFERENCE = {2768156407, 444471228, 9722584, 626544054, 1493973799, 1856990077, 1578688043, 3311376024, 3668920656, 3729526791}

-- Every app the phone knows, from its home screen and the unlocked ones.
-- The first non-empty list is dumped to the log once: id, label, name and
-- whether it is a custom (modded) tile. That dump is how you can see which
-- stock screen ids are already claimed by other mods' tiles.
local listed_apps = false
local function list_apps(home_only)
    local out = {}
    if phone == nil then
        return out
    end
    local sources = if home_only then { phone.home_apps } else { phone.home_apps, phone.unlocked_apps }
    for _, fn in sources do
        if fn ~= nil then
            local ok, list = pcall(fn)
            if ok and type(list) == "table" then
                for _, a in ipairs(list) do
                    if type(a) == "table" then
                        table.insert(out, a)
                    end
                end
            end
        end
    end
    if #out > 0 and not listed_apps then
        listed_apps = true
        for _, a in ipairs(out) do
            log(string.format("app id=%s tile=%s slot=%s label=%s name=%s custom=%s", tostring(a.id), tostring(a.tile_id), tostring(a.slot),
                tostring(a.label_hash), tostring(a.display_name), tostring(a.custom)))
        end
    end
    return out
end

-- A tile cloned from a stock app reports that stock app's numeric id in the
-- phone's list, so a stock id that also appears as a custom tile is already
-- used by another mod. We clone the first free stock id (Settings avoided
-- while anything else is free). The pick is never saved: our own tile is
-- recognised by its label on reload, so any other mod stays compatible.
-- Returns (stock id or nil, whether the phone listed its apps).
local function pick_clone()
    local stock, taken = {}, {}
    for _, a in ipairs(list_apps(false)) do
        if type(a.id) == "number" then
            if a.custom then
                -- a cloned or custom tile: the screen is in use
                if not label_is_ours(a) then
                    taken[a.id] = true
                    if type(a.tile_id) == "number" then
                        taken[a.tile_id] = true
                    end
                end
            else
                table.insert(stock, a.id)
            end
        end
    end
    local function first_free(avoid)
        for _, id in ipairs(stock) do
            if not taken[id] and not (avoid and AVOID[id]) then
                return id
            end
        end
        return nil
    end
    -- Dev override: CLONE_OF may be ANY stock app id the dev chooses
    -- (Settings, WhatUp, Messages, ...). Detection below is generic: it
    -- matches by label/slot and by whichever stock id we cloned, so it
    -- works for every stock screen, not just Settings.
    if CLONE_OF ~= nil then
        return CLONE_OF, true
    end
    -- Queue: first stock screen in preference order that no other mod
    -- tile has cloned yet (taken[] includes hardcoded apps like
    -- OberDriver's Settings clone). Recomputed fresh, never saved.
    for _, want in ipairs(CLONE_PREFERENCE) do
        if not taken[want] then
            for _, id in ipairs(stock) do
                if id == want then
                    return want, true
                end
            end
        end
    end
    -- Otherwise take the first FREE stock screen (not claimed by another
    -- mod tile; Settings avoided only as a preference, used if it is the
    -- only one left). Distinct clones per app also make ids discriminate.
    local id = first_free(true) or first_free(false)
    if id ~= nil then
        return id, true
    end
    return nil, #stock > 0
end

-- The phone's app registry outlives hot reloads: a stale entry can hold our
-- name while its tile is not on the home screen. Adopt a live tile, or remove
-- the dead registrations.
local function find_live_tile()
    for _, a in ipairs(list_apps(true)) do
        if label_is_ours(a) then
            adopted_clone_stock = a.tile_id
            return a.id
        end
    end
    return nil
end

local function remove_stale()
    local n = 0
    for _, a in ipairs(list_apps(false)) do
        if label_is_ours(a) and phone.app_remove ~= nil then
            local ok, done = pcall(phone.app_remove, a.id)
            if ok and done then
                n += 1
            end
        end
    end
    return n
end

local last_add_error = nil

local function add_app()
    if app_id ~= nil or phone == nil then
        return
    end
    if icon_key == nil and gameui ~= nil and gameui.picture_load ~= nil then
        local ok, key = pcall(gameui.picture_load, ICON_PATH, "example_phone_icon")
        if ok and type(key) == "string" then
            icon_key = key
        end
    end
    local stock, listed = pick_clone()
    if stock == nil and not listed then
        -- The phone has not listed its apps yet (it only does while open).
        -- Register now with the fallback stock screen so the tile is
        -- pending before the first grid fill and lands on the first open.
        stock = CLONE_OF or FALLBACK_STOCK -- register at load; nothing saved
        if stock == nil then
            if not waited_for_list then
                waited_for_list = true
                log("waiting for the phone's app list (open the phone once)")
            end
            return
        end
    end
    stock = stock or CLONE_OF

    -- Try our id; when it is taken, adopt a live tile or clear the dead
    -- registration and go again, moving to the next id if needed.
    local function do_add(id_try)
        if stock ~= nil then
            return pcall(phone.app_add, id_try, APP_LABEL, icon_key, stock)
        end
        return pcall(phone.app_add, id_try, APP_LABEL, icon_key)
    end
    local order = { APP_ID, APP_ID .. "_2", APP_ID .. "_3", APP_ID .. "_4", APP_ID .. "_5" }
    local cleared = false
    local i = 1
    while i <= #order do
        local id_try = order[i]
        local ok, id, err = do_add(id_try)
        if ok and type(id) == "number" and id ~= 0 then
            app_id = id
            clone_stock = stock
            log("tile " .. tostring(id) .. " as '" .. id_try
                .. "'" .. (if stock ~= nil then " cloning " .. tostring(stock) else " (no free stock screen)"))
            return
        end
        local why = tostring(if ok then err else id)
        if why ~= "already_registered" then
            if why ~= last_add_error then
                last_add_error = why
                log("app_add failed: " .. why)
            end
            return
        end
        if i == 1 and not cleared then
            cleared = true
            local live = find_live_tile()
            if live ~= nil then
                app_id = live
                clone_stock = adopted_clone_stock
                log("tile adopted " .. tostring(live))
                return
            end
            local removed = remove_stale()
            if removed > 0 then
                log("stale registrations removed: " .. removed)
                table.insert(order, 1, APP_ID) -- the same id again, registry now clear
                i = 0 -- the increment below makes this 1
            end
        end
        i += 1
    end
    if last_add_error ~= "no_free_id" then
        last_add_error = "no_free_id"
        log("no free tile id")
    end
end

-- The tile reports a launch as a positive number at the poll.
launches = function()
    if app_id == nil or phone == nil or phone.app_poll == nil then
        return 0
    end
    local n = 0
    for _ = 1, 8 do
        local ok, got = pcall(phone.app_poll, app_id)
        if not (ok and got == app_id) then
            break
        end
        n += 1
    end
    return n
end

-- ---------------------------------------------------------------------------
-- Tick
-- ---------------------------------------------------------------------------

local next_clock = 0

vise.on_tick(function(dt)
    clock += dt

    -- The tile: retried until the phone takes it. The app list (which stock
    -- screens are claimed) is only readable while the phone is open, and a
    -- new tile lands at the next home grid fill - so retry fast, and at once
    -- when the phone opens.
    local phone_open_now = phone ~= nil and phone.is_open()
    if phone_open_now and not phone_was_open then
        next_add = 0
    end
    phone_was_open = phone_open_now
    if app_id == nil and clock >= next_add then
        next_add = clock + 0.1
        add_app()
    end

    -- the game's clock, for the phone's status line
    if clock >= next_clock then
        next_clock = clock + 5
        local okh, h = call("CLOCK::GET_CLOCK_HOURS", "->i32")
        local okm, m = call("CLOCK::GET_CLOCK_MINUTES", "->i32")
        if okh and okm and type(h) == "number" and type(m) == "number" then
            game_hour, game_minute = h, m
        end
    end

    -- the tile was pressed: our screen is opening
    if launches() > 0 then open_ours() end

    focus_tick()
    phone_tick()
    if in_ours and phone ~= nil and not phone.is_open() then
        in_ours = false
        focus_ours_at = nil
        focus_now_ours = false
    end
    if in_ours then
        claim_overlay()
        hold_controls()
        input_tick()
    else
        release_overlay()
    end
    render(dt)
end)

vise.on_unload(function()
    release_overlay()
    in_ours = false
    detach()
    if icon_key ~= nil and gameui ~= nil then
        pcall(gameui.picture_release, icon_key)
    end
end)

log("loaded")
