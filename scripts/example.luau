-- Example — a pure-VISE phone app rendered INTO the handset.
--
-- Tile: a clone of a free stock app screen, allocated by phone_clone_pool
-- (FIFO queue across apps; lands at the next grid fill, then persists
-- across every phone open; live tiles are adopted on hot reload).
--
-- Open/close: detected the same tick via the phone's UIEVENTS channel
-- (ACTION_OPEN / ACTION_CLOSE / ACTION_BACK peeked before the stock
-- screen builds), with screen_state focus as corroboration.
--
-- Screen: raw script-sprite draws (own glyph-atlas text, no overlay
-- backend) painted into a render target linked onto the handset entity.
-- While ours is open, phone navigation controls are disabled every tick
-- and action messages are popped off the queue, so the stock screen
-- underneath stays inert. On close the handset's previous target is
-- restored and ours freed. Our label overrides the stock pill name.
--
-- Controls: DPAD/stick or arrows = move, A/ENTER = activate, LEFT/RIGHT =
-- adjust choice rows, B/BACKSPACE = close. F9 reinstalls after uninstall.

local Glyphs = require("apheira_glyphs")
local ViseHelpers = require("vise_helpers")
local VehicleHelpers = require("vehicle_helpers")
local ClonePool = require("phone_clone_pool")

local W, H, RT_FORMAT, WARM = 690, 1206, 28, 3
local APP_ID = "example"
local APP_LABEL = "Example"
local ICON_PATH = "media/example.png"

-- Phone UI event protocol (build 1.0.2.1).
local CHANNEL = 0xC44A10D7
local MSG_FOCUS, MSG_ACTION = 0x984750E7, 0xB841988C
local ACTION_OPEN, ACTION_CLOSE, ACTION_BACK = 0xE15DE0A1, 0xDE4D21CB, 0x728E4B44
local FOCUS_KEPT = 0.5

local TIMES = { { "Morning 8:00", 8 }, { "Noon 12:00", 12 }, { "Evening 18:00", 18 }, { "Night 0:00", 0 } }
local WEATHERS = {
    { "Extra Sunny", "EXTRASUNNY" }, { "Clear", "CLEAR" }, { "Overcast", "OVERCAST" },
    { "Rain", "RAIN" }, { "Thunder", "THUNDER" }, { "Foggy", "FOGGY" },
}

local function stored(key, fallback)
    local v = vise.storage.get(key)
    if v == nil then return fallback end
    return v
end

local stamina_on = stored("infinite_stamina", false) == true
local ragdoll_off = stored("no_ragdoll", false) == true
local time_idx = math.clamp(math.floor(tonumber(stored("time_idx", 2)) or 2), 1, #TIMES)
local weather_idx = math.clamp(math.floor(tonumber(stored("weather_idx", 1)) or 1), 1, #WEATHERS)
local installed = stored("uninstalled", false) ~= true

local phone_app_id = nil
local icon_key = nil
local saved_clone = nil -- runtime only: the pool returns the claimed stock id
local overridden_label_hash = nil
local retry_left = 0.0
local said_offline = false
local info_timer = 0.0

local in_ours = false
local sel = 2
local scroll = 0
local focus_ours_at = nil
local grid_focus_tile = 0
local stock_focus_ticks = 0
local home_cleared_seen = nil

local function log(msg) vise.log("[Example] " .. msg) end
local function now() return vise.time.clock() end

local function phone_table()
    if type(vise.gameui) == "table" and type(vise.gameui.phone) == "table" then
        return vise.gameui.phone
    end
    return nil
end

local failures = {}
local function ncall(name, sig, ...)
    local res = table.pack(pcall(vise.native.call, name, sig, ...))
    if not res[1] then
        local key = name .. ": " .. tostring(res[2])
        if not failures[key] then
            failures[key] = true
            log(key)
        end
        return false
    end
    return true, table.unpack(res, 2, res.n)
end

local function apply_persistent_flags()
    local ped = ViseHelpers.player_ped()
    if ped == nil then return end
    if stamina_on then ViseHelpers.set_infinite_stamina(ped, true) end
    if ragdoll_off then ViseHelpers.set_no_ragdoll(ped, true) end
end

local function info_line()
    local ok, h, m = ViseHelpers.get_clock()
    local clock = if ok then string.format("%02d:%02d", h, m) else "??:??"
    local ped = ViseHelpers.player_ped()
    if ped ~= nil then
        local ok2, x, y, z = ViseHelpers.entity_coords(ped)
        if ok2 then
            return string.format("Clock %s - Player %.0f, %.0f, %.0f", clock, x, y, z)
        end
    end
    return "Clock " .. clock .. " - Player ?"
end

-- Our name everywhere the stock screen would say its own: serve our label
-- under our hash, and override the cloned stock app's label hash.
local function apply_name_override()
    if type(vise.gameui) ~= "table" or not vise.gameui.available() then return end
    local mine = vise.joaat(APP_LABEL)
    pcall(vise.gameui.text_set, mine, APP_LABEL)
    if saved_clone == nil then return end
    local known_lh = ClonePool.label_hash_for(saved_clone)
    if known_lh ~= nil then
        pcall(vise.gameui.text_override, known_lh, APP_LABEL)
        overridden_label_hash = known_lh
        return
    end
    local ph = phone_table()
    if ph == nil then return end
    for _, get in ipairs({ ph.home_apps, ph.unlocked_apps }) do
        if type(get) == "function" then
            local ok, list = pcall(get)
            if ok and type(list) == "table" then
                for _, a in ipairs(list) do
                    if type(a) == "table" and not a.custom and type(a.label_hash) == "number"
                        and (a.id == saved_clone or a.tile_id == saved_clone) then
                        local lh = a.label_hash
                        if lh ~= 0 and lh ~= mine then
                            pcall(vise.gameui.text_override, lh, APP_LABEL)
                            overridden_label_hash = lh
                        end
                        return
                    end
                end
            end
        end
    end
end

local function do_uninstall()
    installed = false
    in_ours = false
    vise.storage.set("uninstalled", true)
    ClonePool.release(APP_ID, saved_clone)
    local ph = phone_table()
    if phone_app_id ~= nil and ph ~= nil then
        ph.app_remove(phone_app_id)
    end
    phone_app_id = nil
    log("uninstalled (press F9 to reinstall)")
end

local function build_rows()
    local time_labels, weather_labels = {}, {}
    for i, t in ipairs(TIMES) do time_labels[i] = t[1] end
    for i, w in ipairs(WEATHERS) do weather_labels[i] = w[1] end
    return {
        { kind = "header", label = "Player" },
        { kind = "action", label = "Heal Player", detail = "full health",
          on_select = function()
              local ped = ViseHelpers.player_ped()
              if ped ~= nil and ViseHelpers.set_entity_health(ped, 200) then
                  log("healed")
              else
                  log("heal failed (no player ped?)")
              end
          end },
        { kind = "action", label = "Teleport to Waypoint", detail = "map marker",
          on_select = function()
              local ped = ViseHelpers.player_ped()
              local ok, x, y, z = ViseHelpers.get_waypoint_coords()
              if ped ~= nil and ok and ViseHelpers.teleport_entity(ped, x, y, z + 1.5) then
                  log("teleported to waypoint")
              else
                  log("no waypoint set")
              end
          end },
        { kind = "toggle", label = "Infinite Stamina", value = stamina_on,
          on_change = function(v)
              stamina_on = v == true
              vise.storage.set("infinite_stamina", stamina_on)
              local ped = ViseHelpers.player_ped()
              if ped ~= nil then ViseHelpers.set_infinite_stamina(ped, stamina_on) end
          end },
        { kind = "toggle", label = "No Ragdoll", value = ragdoll_off,
          on_change = function(v)
              ragdoll_off = v == true
              vise.storage.set("no_ragdoll", ragdoll_off)
              local ped = ViseHelpers.player_ped()
              if ped ~= nil then ViseHelpers.set_no_ragdoll(ped, ragdoll_off) end
          end },
        { kind = "header", label = "Vehicle" },
        { kind = "action", label = "Repair Vehicle", detail = "fixed + clean",
          on_select = function()
              local veh = ViseHelpers.current_vehicle()
              if veh ~= nil and ViseHelpers.repair_vehicle(veh) then
                  log("vehicle repaired")
              else
                  log("not in a vehicle")
              end
          end },
        { kind = "action", label = "Flip Vehicle Upright", detail = "on its wheels",
          on_select = function()
              local veh = ViseHelpers.current_vehicle()
              if veh ~= nil and VehicleHelpers.flip_upright(veh) then
                  log("vehicle flipped upright")
              else
                  log("not in a vehicle")
              end
          end },
        { kind = "header", label = "World" },
        { kind = "choice", label = "Time of Day", choices = time_labels, value = time_idx,
          on_change = function(v)
              time_idx = math.clamp(math.floor(tonumber(v) or 1), 1, #TIMES)
              vise.storage.set("time_idx", time_idx)
              ViseHelpers.set_clock(TIMES[time_idx][2], 0, 0)
          end },
        { kind = "choice", label = "Weather", choices = weather_labels, value = weather_idx,
          on_change = function(v)
              weather_idx = math.clamp(math.floor(tonumber(v) or 1), 1, #WEATHERS)
              vise.storage.set("weather_idx", weather_idx)
              ViseHelpers.set_weather(WEATHERS[weather_idx][2], 2.0)
          end },
        { kind = "info", label = info_line() },
        { kind = "uninstall", label = "Uninstall App", on_select = do_uninstall },
    }
end

local rows = build_rows()

local function selectable(row)
    return row.kind == "action" or row.kind == "toggle" or row.kind == "choice" or row.kind == "uninstall"
end

local function move_selection(delta)
    local i = sel
    for _ = 1, #rows do
        i += delta
        if i < 1 then i = #rows elseif i > #rows then i = 1 end
        if selectable(rows[i]) then
            sel = i
            return
        end
    end
end

local function activate_row()
    local row = rows[sel]
    if row == nil then return end
    if row.kind == "action" or row.kind == "uninstall" then
        if row.on_select then row.on_select() end
    elseif row.kind == "toggle" then
        row.value = not row.value
        if row.on_change then row.on_change(row.value) end
    end
end

local function adjust_row(delta)
    local row = rows[sel]
    if row == nil or row.kind ~= "choice" then return end
    local idx = math.clamp(math.floor(tonumber(row.value) or 1) + delta, 1, #row.choices)
    if idx ~= row.value then
        row.value = idx
        if row.on_change then row.on_change(idx) end
    end
end

-- ---------------- handset render target + raw sprite painting ----------------

local rt = { id = -1, was = -1, entity = nil, linked = false, drawn = 0 }
local relink_noted = false

local function locate_handset()
    local okp, ped = ncall("PLAYER::PLAYER_PED_ID", "->h")
    if not okp or type(ped) ~= "string" then return nil end
    local okm, model = ncall("MOBILE::_GET_MOBILE_PHONE_MODEL_FOR_PED", "h->u32", ped)
    if not okm or type(model) ~= "number" then return nil end
    for _, name in { "ENTITY::_GET_ENTITY_ATTACHED_TO_PED_RIGHT_HAND", "ENTITY::_GET_ENTITY_ATTACHED_TO_PED_LEFT_HAND" } do
        local ok, entity = ncall(name, "h->h", ped)
        if ok and type(entity) == "string" and vise.native.handle_valid(entity) then
            local ok2, m = ncall("ENTITY::GET_ENTITY_MODEL", "h->u32", entity)
            if ok2 and m == model then return entity end
        end
    end
    return nil
end

local function rt_detach()
    if rt.id >= 0 then
        if rt.linked and rt.entity ~= nil and vise.native.handle_valid(rt.entity) and rt.was >= 0 then
            ncall("GRAPHICS::_UPDATE_RENDER_TARGET_ON_ENTITY", "h,i32,i32->i32", rt.entity, 0, rt.was) -- vise-validate: ignore
        end
        ncall("GRAPHICS::_DEALLOCATE_RENDER_TARGET", "i32->", rt.id)
    end
    rt = { id = -1, was = -1, entity = nil, linked = false, drawn = 0 }
end

local function rt_attach()
    local entity = locate_handset()
    if entity == nil then return false end
    if rt.entity ~= nil and rt.entity ~= entity then
        rt_detach()
    end
    if rt.id < 0 then
        local ok, id = ncall("GRAPHICS::_ALLOCATE_RENDER_TARGET", "i32,i32,i32,b->i32", W, H, RT_FORMAT, false)
        if not ok or type(id) ~= "number" or id < 0 then return false end
        rt.id, rt.entity, rt.linked, rt.drawn = id, entity, false, 0
        local okw, was = ncall("HUD::_GET_ENTITY_RENDER_TARGET_ID", "h,i32->i32", entity, 0)
        rt.was = if okw and type(was) == "number" then was else -1
        log("allocated RT " .. tostring(rt.id) .. " was " .. tostring(rt.was))
    end
    rt.entity = entity
    return true
end

local pics = {}
local pics_loaded = false

local function load_pic(path, name)
    local g = vise.gameui
    if type(g) ~= "table" or g.picture_load == nil then return end
    local ok, key, err = pcall(g.picture_load, path, name)
    if ok and key then
        pics[name] = { key = tostring(key), hash = vise.joaat(name) }
    else
        log("picture " .. name .. " not loaded: " .. tostring(if ok then err else key))
    end
end

local function ensure_pics()
    if pics_loaded then return end
    pics_loaded = true
    load_pic("media/apheira_px.png", "toolkit_px")
    load_pic("media/apheira_glyphs.png", "toolkit_glyphs")
end

local SPRITE_SIG = "u64,u32,f32,f32,f32,f32,f32,i32,i32,i32,i32,f32,f32,f32,f32->"

local function sprite(pic, x, y, w, h, c, u1, v1, u2, v2)
    if pic == nil then return end
    ncall("GRAPHICS::_DRAW_SCRIPT_SPRITE_WITH_UV", SPRITE_SIG,
        pic.key, pic.hash, (x + w / 2) / W, (y + h / 2) / H, w / W, h / H, 0.0,
        c[1], c[2], c[3], c[4] or 255, u1, v1, u2, v2)
end

local function rect(x, y, w, h, c)
    sprite(pics.toolkit_px, x, y, w, h, c, 0.25, 0.25, 0.75, 0.75)
end

local function bordered_card(x, y, w, h, outline, fill)
    rect(x, y, w, h, outline)
    rect(x + 3, y + 3, w - 6, h - 6, fill)
end

local function text_width(s, face, size)
    local f = Glyphs.faces[face]
    if f == nil then return 0 end
    local total, last = 0, 0
    for i = 1, #s do
        local code = string.byte(s, i)
        local g = f.glyphs[code]
        if g ~= nil then
            total += g[7] + (f.kern[last * 65536 + code] or 0)
            last = code
        end
    end
    return total * size / f.px
end

local function text(x, y, s, face, size, c, align)
    local f = Glyphs.faces[face]
    local pic = pics.toolkit_glyphs
    if f == nil or pic == nil then return end
    local scale = size / f.px
    local tw = text_width(s, face, size)
    local pen = if align == "right" then x - tw elseif align == "center" then x - tw / 2 else x
    local last = 0
    for i = 1, #s do
        local code = string.byte(s, i)
        local g = f.glyphs[code]
        if g ~= nil then
            pen += (f.kern[last * 65536 + code] or 0) * scale
            last = code
            if g[3] > 0 then
                sprite(pic, pen + g[5] * scale, y + g[6] * scale, g[3] * scale, g[4] * scale, c,
                    g[1] / Glyphs.width, g[2] / Glyphs.height, (g[1] + g[3]) / Glyphs.width, (g[2] + g[4]) / Glyphs.height)
            end
            pen += g[7] * scale
        end
    end
end

local WHITE = { 225, 225, 228, 255 }
local MUTED = { 120, 120, 128, 255 }
local DIM = { 80, 80, 90, 255 }
local BG = { 6, 6, 8, 255 }
local CARD = { 205, 205, 212, 255 }
local CARD_LINE = { 150, 150, 158, 255 }
local INK = { 12, 12, 16, 255 }
local ACCENT = { 120, 72, 220, 255 }

local function paint()
    rect(0, 0, W, H, BG)
    text(32, 66, "EXAMPLE", "semibold", 50, WHITE)
    rect(0, 150, W, 3, ACCENT)

    local row_h, row_gap = 88, 14
    local list_y = 176
    local list_bottom = H - 96
    local visible_count = math.max(1, math.floor((list_bottom - list_y + row_gap) / (row_h + row_gap)))
    if sel <= scroll then scroll = sel - 1
    elseif sel > scroll + visible_count then scroll = sel - visible_count end

    local y = list_y
    for i = scroll + 1, math.min(#rows, scroll + visible_count) do
        local row = rows[i]
        local selected = i == sel
        if row.kind == "header" then
            text(36, y + 6, string.upper(row.label), "semibold", 24, ACCENT)
        elseif row.kind == "info" then
            text(36, y + 10, row.label, "regular", 24, DIM)
        else
            bordered_card(28, y, W - 56, row_h, if selected then ACCENT else CARD_LINE, CARD)
            text(56, y + 26, row.label, if selected then "bold" else "regular", 32, INK)
            local right = row.detail
            if row.kind == "toggle" then
                right = if row.value then "ON" else "OFF"
            elseif row.kind == "choice" then
                local idx = math.clamp(math.floor(tonumber(row.value) or 1), 1, #row.choices)
                right = "< " .. row.choices[idx] .. " >"
            end
            if right ~= nil and right ~= "" then
                text(W - 52, y + 32, right, "regular", 24, MUTED, "right")
            end
        end
        y += row_h + row_gap
    end
    text(32, H - 64, "d-pad/arrows move - A/ENTER select - B back", "regular", 20, DIM)
end

local function paint_frame()
    ensure_pics()
    if pics.toolkit_px == nil or pics.toolkit_glyphs == nil then return end
    if not rt_attach() then return end
    ncall("HUD::SET_TEXT_RENDER_ID", "i32->", rt.id)
    local ok, err = pcall(paint)
    ncall("HUD::SET_TEXT_RENDER_ID", "i32->", 0)
    if not ok then
        log("paint: " .. tostring(err))
        return
    end
    rt.drawn += 1
    -- Link (and re-link only when the stock screen has displaced us):
    -- the stock screen asserts its own target when it opens, possibly
    -- after our first link, so check every frame and put ours back.
    local okc, cur = ncall("HUD::_GET_ENTITY_RENDER_TARGET_ID", "h,i32->i32", rt.entity, 0)
    if okc and type(cur) == "number" and cur ~= rt.id then
        ncall("GRAPHICS::_UPDATE_RENDER_TARGET_ON_ENTITY", "h,i32,i32->i32", rt.entity, 0, rt.id) -- vise-validate: ignore
        if not rt.linked then
            log("handset linked to " .. APP_LABEL .. " RT " .. tostring(rt.id) .. " (was showing " .. tostring(cur) .. ")")
        elseif not relink_noted then
            relink_noted = true
            log("stock displaced our RT (now " .. tostring(cur) .. "), re-linked")
        end
        rt.linked = true
    elseif okc then
        rt.linked = true
    end
end

-- ---------------- phone event detection (UIEVENTS peek) ----------------

local NAV_CONTROLS = {}
for _, name in ipairs({
    "INPUT_FRONTEND_NAV_UP", "INPUT_FRONTEND_NAV_DOWN", "INPUT_FRONTEND_NAV_LEFT", "INPUT_FRONTEND_NAV_RIGHT",
    "INPUT_FRONTEND_UP", "INPUT_FRONTEND_DOWN", "INPUT_FRONTEND_LEFT", "INPUT_FRONTEND_RIGHT",
    "INPUT_GAME_MENU_UP", "INPUT_GAME_MENU_DOWN", "INPUT_GAME_MENU_LEFT", "INPUT_GAME_MENU_RIGHT",
    "INPUT_CELLPHONE_UP", "INPUT_CELLPHONE_DOWN", "INPUT_CELLPHONE_LEFT", "INPUT_CELLPHONE_RIGHT",
    "INPUT_CELLPHONE_SCROLL_FORWARD", "INPUT_CELLPHONE_SCROLL_BACKWARD",
}) do
    table.insert(NAV_CONTROLS, vise.joaat(name))
end

local function hold_navigation()
    for _, control in ipairs(NAV_CONTROLS) do
        pcall(vise.native.call, "PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, control, true)
    end
end

local function leave_ours(why)
    if not in_ours then return end
    in_ours = false
    home_cleared_seen = nil
    rt_detach()
    log("screen left (" .. why .. ")")
end

local function enter_ours(how)
    in_ours = true
    relink_noted = false
    sel = 2
    scroll = 0
    rows = build_rows()
    apply_persistent_flags()
    apply_name_override()
    log("opened via " .. how)
end

-- All launches reported for our handle right now (drained).
local function launches()
    local ph = phone_table()
    if ph == nil or phone_app_id == nil or type(ph.app_poll) ~= "function" then return 0 end
    local n = 0
    for _ = 1, 8 do
        local ok, got = pcall(ph.app_poll, phone_app_id)
        local hit = ok and ((type(got) == "number" and got ~= 0) or got == true)
        if not hit then break end
        n += 1
    end
    return n
end

local function focus_tick()
    local ph = phone_table()
    if ph == nil or phone_app_id == nil or type(ph.screen_state) ~= "function" then return end
    local ok, s = pcall(ph.screen_state)
    if not ok or type(s) ~= "table" then return end
    local cleared = if type(s.home_clear_generation) == "number" then s.home_clear_generation else nil
    if in_ours then
        if home_cleared_seen == nil then
            home_cleared_seen = cleared
        elseif cleared ~= nil and cleared ~= home_cleared_seen then
            leave_ours("home returned without a message")
            return
        end
    end
    if (s.focused_app_kind == "vise_app" and s.focused_app_id == phone_app_id)
        or (saved_clone ~= nil and s.focused_app_id == saved_clone) then
        focus_ours_at = now()
    elseif s.focused_app_kind ~= "none" then
        focus_ours_at = nil
    end
end

local function phone_tick()
    local okp, pending = ncall("UIEVENTS::EVENTS_UI_IS_PENDING", "u32->b", CHANNEL)
    if not okp or not pending then return end
    -- Launches counted at earlier peeks are stale for this open.
    launches()
    local msg = buffer.create(128)
    local ok, got = ncall("UIEVENTS::EVENTS_UI_PEEK_MESSAGE", "u32,buf->b", CHANNEL, msg)
    if not ok or not got then return end
    local kind = buffer.readu32(msg, 0)
    local arg = buffer.readu32(msg, 8)

    if kind == MSG_FOCUS then
        if arg ~= 0 then
            grid_focus_tile = arg
            if in_ours then leave_ours("tile focus") end
        end
    elseif kind == MSG_ACTION and arg == ACTION_OPEN and not in_ours then
        local ours_recently = focus_ours_at ~= nil and (now() - focus_ours_at) <= math.max(FOCUS_KEPT, 2.0)
        local grid_ours = grid_focus_tile == phone_app_id
            or (saved_clone ~= nil and grid_focus_tile == saved_clone)
        if launches() > 0 or ours_recently or grid_ours then
            enter_ours("event open")
            home_cleared_seen = nil
        else
            log("open peek not counted ours: grid_focus=" .. tostring(grid_focus_tile)
                .. " ours=" .. tostring(phone_app_id) .. " stock=" .. tostring(saved_clone))
        end
    elseif kind == MSG_ACTION and arg == ACTION_CLOSE then
        leave_ours("closed")
    elseif in_ours and kind == MSG_ACTION and arg == ACTION_BACK then
        leave_ours("back")
    elseif in_ours and kind == MSG_ACTION then
        -- A press meant for the stock screen underneath: take it off the
        -- queue so it never acts. Our own input is read separately.
        ncall("UIEVENTS::EVENTS_UI_POP_MESSAGE", "u32->", CHANNEL)
    end
end

-- ---------------- input ----------------

local function pressed(name)
    local ok, down = pcall(vise.input.just_pressed, name)
    return ok and down == true
end

local function pad_pressed(name)
    local ok, down = pcall(vise.input.pad_just_pressed, name)
    return ok and down == true
end

local function handle_input()
    if pressed("UP") or pad_pressed("DPAD_UP") then
        move_selection(-1)
    elseif pressed("DOWN") or pad_pressed("DPAD_DOWN") then
        move_selection(1)
    elseif pressed("LEFT") or pad_pressed("DPAD_LEFT") then
        adjust_row(-1)
    elseif pressed("RIGHT") or pad_pressed("DPAD_RIGHT") then
        adjust_row(1)
    elseif pressed("ENTER") or pressed("RETURN") or pad_pressed("A") or pad_pressed("CROSS") then
        activate_row()
    elseif pressed("BACKSPACE") or pad_pressed("B") or pad_pressed("CIRCLE") then
        leave_ours("back key")
    end
end

local function unregister_tile()
    local ph = phone_table()
    if phone_app_id ~= nil and ph ~= nil then
        ph.app_remove(phone_app_id)
    end
    phone_app_id = nil
end

log("loaded (in-handset RT screen, event-detected)")

vise.on_tick(function(dt)
    ClonePool.pump(dt)

    if installed and phone_app_id == nil then
        retry_left -= dt
        if retry_left <= 0 then
            retry_left = 2.0
            if type(vise.gameui) == "table" and vise.gameui.available() then
                if icon_key == nil then
                    local key = vise.gameui.picture_load(ICON_PATH)
                    if type(key) == "string" then icon_key = key end
                end
                if icon_key ~= nil then
                    ensure_pics()
                    ClonePool.request({
                        key = APP_ID, name = APP_ID, label = APP_LABEL,
                        icon_key = icon_key,
                        on_done = function(ok, id, stock, err)
                            if ok then
                                phone_app_id = id
                                if type(stock) == "number" then
                                    saved_clone = stock
                                end
                                apply_name_override()
                                log("tile " .. tostring(id) .. " cloning stock " .. tostring(stock))
                            else
                                retry_left = 2.0
                                log("tile request failed: " .. tostring(err))
                            end
                        end,
                    })
                end
            elseif not said_offline then
                said_offline = true
                log("gameui unavailable: " .. tostring(type(vise.gameui) == "table" and vise.gameui.status() or "no table"))
            end
        end
    end

    if pressed("F9") and not installed then
        installed = true
        vise.storage.set("uninstalled", false)
        log("reinstalled")
    end

    focus_tick()
    phone_tick()


    if in_ours and installed then
        hold_navigation()
        handle_input()
        if in_ours then
            info_timer += dt
            if info_timer >= 1.0 then
                info_timer = 0.0
                for _, row in ipairs(rows) do
                    if row.kind == "info" then row.label = info_line() end
                end
            end
            paint_frame()
        end
    end
end)

vise.on_unload(function()
    rt_detach()
    if overridden_label_hash ~= nil and type(vise.gameui) == "table" then
        pcall(vise.gameui.text_clear, overridden_label_hash)
    end
    unregister_tile()
end)
