-- Example phone app for VISE (GTA VI 1.0.2.1)
-- ===========================================
--
-- A complete, minimal example of an app that lives ON the in-game phone:
-- a tile on the iFruit home screen, a real phone screen when you press it,
-- and a UI of our own drawn on the handset in the player's hand.
--
-- How it works
-- ------------
-- 1. vise.gameui.phone.app_add registers a tile. Passing a stock app id
--    (CLONE_OF, the Settings app) makes the phone open a real screen for our
--    tile instead of doing nothing - the stock screen is the "host" we take
--    over. The id is ours, the screen is a clone.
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
-- Copy this file into <game>\scripts\ and it loads on its own. Edit the rows,
-- the colours or the paint() function to make it your app.

local D = require("ui_kit_draw") -- VISE SDK helper: draws into the game's frame

local N = vise.native
local gameui = vise.gameui
local phone = if type(gameui) == "table" and type(gameui.phone) == "table" then gameui.phone else nil

-- ---------------------------------------------------------------------------
-- Settings
-- ---------------------------------------------------------------------------

local APP_ID = "example_phone" -- our own id, any unique string
local APP_LABEL = "Example" -- the name under the tile
local ICON_PATH = "media/example_phone.png" -- relative to the scripts folder
local CLONE_OF = 0xA4FEB6F7 -- the Settings app: the screen our tile opens

-- the phone's UI event channel and message ids (1.0.2.1)
local CHANNEL = 0xC44A10D7
local MSG_ACTION = 0xB841988C
local ACTION_OPEN = 0xE15DE0A1
local ACTION_CLOSE = 0xDE4D21CB
local ACTION_BACK = 0x728E4B44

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
            local ok2, m = call("ENTITY::GET_ENTITY_MODEL", "h->u32", entity)
            if ok2 and m == model then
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
local function render(dt)
    if not in_ours then
        detach()
        return
    end
    if not attach() then
        return
    end
    D.begin_frame(dt)
    if D.backend() ~= "game" then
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
        return
    end
    rt.drawn += 1
    if not rt.linked and rt.drawn >= WARM then
        -- The return value is a constant stub; the screen swap is the side effect we keep.
        call("GRAPHICS::_UPDATE_RENDER_TARGET_ON_ENTITY", "h,i32,i32->i32", rt.entity, 0, rt.id) -- vise-validate: ignore
        rt.linked = true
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

local function phone_tick()
    local okp, pending = call("UIEVENTS::EVENTS_UI_IS_PENDING", "u32->b", CHANNEL)
    if not okp or not pending then
        return
    end
    local msg = buffer.create(128)
    local ok, got = call("UIEVENTS::EVENTS_UI_PEEK_MESSAGE", "u32,buf->b", CHANNEL, msg)
    if not ok or not got then
        return
    end
    local kind = buffer.readu32(msg, 0)
    local arg = buffer.readu32(msg, 8)
    if kind ~= MSG_ACTION then
        return
    end
    if arg == ACTION_CLOSE or arg == ACTION_BACK then
        if in_ours then
            log(if arg == ACTION_BACK then "back" else "phone closed")
            in_ours = false
        end
    elseif in_ours and arg ~= ACTION_OPEN then
        -- A press in our screen: taken from the queue so the stock screen does not act on it.
        call("UIEVENTS::EVENTS_UI_POP_MESSAGE", "u32->", CHANNEL)
    end
end

-- ---------------------------------------------------------------------------
-- The tile
-- ---------------------------------------------------------------------------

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
    local ok, id, err = pcall(phone.app_add, APP_ID, APP_LABEL, icon_key, CLONE_OF)
    if ok and type(id) == "number" and id ~= 0 then
        app_id = id
        log("tile " .. tostring(id))
    else
        log("app_add failed: " .. tostring(if ok then err else id))
    end
end

-- The tile reports a launch as a positive number at the poll.
local function launches()
    if app_id == nil or phone == nil or phone.app_poll == nil then
        return 0
    end
    local n = 0
    for _ = 1, 8 do
        local ok, got = pcall(phone.app_poll, app_id)
        if not (ok and type(got) == "number" and got > 0) then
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

    -- the tile: retried until the phone takes it
    if app_id == nil and clock >= next_add then
        next_add = clock + 5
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
    if launches() > 0 then
        in_ours = true
        status = "Opened from the home screen"
    end

    phone_tick()
    if in_ours and phone ~= nil and not phone.is_open() then
        in_ours = false
    end
    if in_ours then
        hold_controls()
        input_tick()
    end
    render(dt)
end)

vise.on_unload(function()
    in_ours = false
    detach()
    if icon_key ~= nil and gameui ~= nil then
        pcall(gameui.picture_release, icon_key)
    end
end)

log("loaded")
