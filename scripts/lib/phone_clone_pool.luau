-- Stock-screen allocator for cloned phone apps.
--
-- Problem: the phone opens a real screen for a custom tile only when the
-- tile clones a stock app (`phone.app_add(name, label, icon, stock_id)`),
-- and each stock screen can be cloned by only one tile. Several modded
-- apps registering at once must not grab the same stock screen.
--
-- Model: a FIFO waitlist. Each pump tries the head request only:
--   1. snapshot the phone's apps (home + unlocked);
--   2. stock ids carried by custom tiles, ids claimed this session, and
--      claims broadcast by other scripts are all "in use";
--   3. take the first in-use-free stock id (unlocked before locked,
--      non-Settings before Settings), record the claim locally and
--      broadcast it, then register the tile;
--   4. the next request in the queue sees that claim and takes the next
--      free screen. If the phone has listed nothing yet, a previously
--      saved pick (or an explicit fallback) is used; otherwise the
--      request waits at the head of the queue until a screen frees up.
-- A tile left over from an earlier load of the same app is adopted
-- instead of duplicated. Claims are released on uninstall.
--
-- API:
--   Pool.request({key, name, label, icon_key, saved_stock?,
--                 fallback_stock?, on_done(ok, tile_id, stock_id, err)})
--   Pool.pump(dt)            -- call every tick
--   Pool.release(key, stock?)
--   Pool.stock_for(key) -> stock_id?

local Pool = {}

local S = {
    pending = {},     -- FIFO array of request tables
    pending_keys = {},-- key -> true
    claims = {},      -- stock id -> owner key
    listeners = false,
    scan_at = 0.0,    -- pump throttle accumulator
    dumped = false,
    catalog = {},     -- learned stock ids, in first-seen order
    catalog_seen = {},-- stock id -> true
    labels = {},      -- stock id -> its label hash (for name override)
    wait_noted = {},  -- key -> true (waiting line already logged)
}

local LAST_RESORT = 0xA4FEB6F7 -- Settings screen; use only when nothing else is free

-- Stock screens on this build's phone, in home-list order, discovered from
-- the phone's own app list (2026-12-26). Seeded so claims can happen at
-- load, before the phone is ever opened; scans append anything new.
local KNOWN_STOCK = {
    3729526791, 3668920656, 626544054, 9722584, 444471228,
    1493973799, 1856990077, 1578688043, 3311376024, 2768156407,
}

for _, id in ipairs(KNOWN_STOCK) do
    S.catalog_seen[id] = true
    table.insert(S.catalog, id)
end

-- Stock label hashes, same discovery source as KNOWN_STOCK (home list
-- order: stock id -> label_hash). Lets apps override the stock screen's
-- name at claim time, before the phone is ever opened.
local KNOWN_LABELS = {
    [3729526791] = 648983013, [3668920656] = 3031388077, [626544054] = 1304043647,
    [9722584] = 868892441, [444471228] = 2196639155, [1493973799] = 884319044,
    [1856990077] = 1358065026, [1578688043] = 1829365085, [3311376024] = 58535824,
    [2768156407] = 1598778991,
}
for id, lh in pairs(KNOWN_LABELS) do
    S.labels[id] = lh
end

local function note(msg)
    vise.log("[stock-pool] " .. msg)
end

local function handset_ui()
    local g = vise.gameui
    if type(g) == "table" and type(g.phone) == "table" then
        return g.phone
    end
    return nil
end

local function hear_claims()
    if S.listeners then return end
    S.listeners = true
    vise.events.on("vise.phone_clone.claimed", function(p)
        if type(p) == "table" and type(p.stock) == "number" then
            S.claims[p.stock] = tostring(p.app or "?")
        end
    end)
    vise.events.on("vise.phone_clone.released", function(p)
        if type(p) == "table" and type(p.stock) == "number" then
            S.claims[p.stock] = nil
        end
    end)
    vise.events.on("vise.phone_clone.catalog", function(p)
        if type(p) == "table" and type(p.stocks) == "table" then
            for _, id in ipairs(p.stocks) do
                if type(id) == "number" and id ~= 0 and not S.catalog_seen[id] then
                    S.catalog_seen[id] = true
                    table.insert(S.catalog, id)
                end
            end
        end
    end)
end

-- Remember stock ids seen in any app-list scan and share them, so other
-- scripts can pick a fallback screen before the phone is ever opened
-- (the same trick as a saved pick, learned once and reused by all apps).
local function learn_catalog(ids)
    local changed = false
    for _, id in ipairs(ids) do
        if type(id) == "number" and id ~= 0 and not S.catalog_seen[id] then
            S.catalog_seen[id] = true
            table.insert(S.catalog, id)
            changed = true
        end
    end
    if changed then
        vise.events.emit("vise.phone_clone.catalog", { stocks = S.catalog })
    end
end

local function catalog_pick()
    for _, avoid_settings in ipairs({ true, false }) do
        for _, id in ipairs(S.catalog) do
            if not S.claims[id] and not (avoid_settings and id == LAST_RESORT) then
                return id
            end
        end
    end
    return nil
end

local function carried_stock(entry)
    if type(entry.tile_id) == "number" and entry.tile_id ~= 0 then
        return entry.tile_id
    end
    return entry.id
end

local function belongs_to(entry, req)
    if entry.display_name == req.label then return true end
    if entry.label_hash == vise.joaat(req.label) then return true end
    if entry.label_hash == vise.joaat(string.lower(req.label)) then return true end
    if req.saved_stock ~= nil and (entry.id == req.saved_stock or carried_stock(entry) == req.saved_stock) then
        return true
    end
    return false
end

local function snapshot(home_only)
    local ph = handset_ui()
    local rows = {}
    if ph == nil then return rows end
    local getters = { ph.home_apps }
    if not home_only and type(ph.unlocked_apps) == "function" then
        table.insert(getters, ph.unlocked_apps)
    end
    for _, get in ipairs(getters) do
        local ok, list = pcall(get)
        if ok and type(list) == "table" then
            for _, entry in ipairs(list) do
                if type(entry) == "table" then
                    table.insert(rows, entry)
                end
            end
        end
    end
    if #rows > 0 and not S.dumped then
        S.dumped = true
        for _, e in ipairs(rows) do
            note(string.format("listed id=%s tile=%s label=%s name=%s custom=%s locked=%s",
                tostring(e.id), tostring(e.tile_id), tostring(e.label_hash),
                tostring(e.display_name), tostring(e.custom), tostring(e.locked)))
        end
    end
    return rows
end

local function choose_stock(req)
    local claimed_here = {}
    for id in pairs(S.claims) do claimed_here[id] = true end

    local candidates = {}
    for _, e in ipairs(snapshot(false)) do
        local sid = carried_stock(e)
        if type(sid) == "number" and sid ~= 0 then
            -- A claimed clone reports back either as custom=true or as a
            -- stock entry carrying a display name (stock tiles have none).
            if e.custom or e.display_name ~= nil then
                if not belongs_to(e, req) then
                    claimed_here[sid] = true
                    if type(e.id) == "number" then claimed_here[e.id] = true end
                end
            else
                if type(e.label_hash) == "number" then
                    S.labels[sid] = e.label_hash
                end
                table.insert(candidates, { id = sid, locked = e.locked == true })
            end
        end
    end

    local candidate_ids = {}
    for _, c in ipairs(candidates) do
        table.insert(candidate_ids, c.id)
    end
    learn_catalog(candidate_ids)

    -- Preference tiers: unlocked non-Settings, then locked non-Settings,
    -- then Settings. Within a tier, home-list order wins.
    for tier = 1, 3 do
        for _, c in ipairs(candidates) do
            if not claimed_here[c.id] then
                local is_settings = c.id == LAST_RESORT
                if (tier == 3)
                    or (tier == 2 and not is_settings and c.locked)
                    or (tier == 1 and not is_settings and not c.locked) then
                    return c.id, #candidates > 0
                end
            end
        end
    end
    return nil, #candidates > 0
end

local function dequeue(req, ok, tile_id, stock, err)
    table.remove(S.pending, 1)
    S.pending_keys[req.key] = nil
    if req.on_done ~= nil then
        pcall(req.on_done, ok, tile_id, stock, err)
    end
end

local function try_head()
    local req = S.pending[1]
    if req == nil then return false end
    local ph = handset_ui()
    if ph == nil or type(ph.app_add) ~= "function" then
        return false
    end

    -- Tile from an earlier load still registered? Adopt it. Clones report
    -- back either as custom=true (first clone) or as a stock entry carrying
    -- our display name with custom=false (later clones) - match both.
    for _, e in ipairs(snapshot(true)) do
        if (e.custom or e.display_name ~= nil) and belongs_to(e, req) then
            local sid = carried_stock(e)
            if type(sid) == "number" and sid ~= 0 then
                S.claims[sid] = req.key
                vise.events.emit("vise.phone_clone.claimed", { app = req.key, stock = sid })
                note(req.key .. ": adopted existing tile " .. tostring(e.id) .. " (stock " .. tostring(sid) .. ")")
                dequeue(req, true, e.id, sid, nil)
                return true
            end
        end
    end

    local stock, listed_any = choose_stock(req)
    if stock == nil and not listed_any then
        stock = req.fallback_stock or catalog_pick()
    end
    if stock == nil then
        if not S.wait_noted[req.key] then
            S.wait_noted[req.key] = true
            note(req.key .. ": queued, no free stock screen yet")
        end
        return false
    end

    S.claims[stock] = req.key
    vise.events.emit("vise.phone_clone.claimed", { app = req.key, stock = stock })

    local ok, id, err = pcall(ph.app_add, req.name, req.label, req.icon_key, stock)
    if ok and type(id) == "number" and id ~= 0 then
        note(req.key .. ": tile " .. tostring(id) .. " cloned from stock " .. tostring(stock))
        dequeue(req, true, id, stock, nil)
        return true
    end

    S.claims[stock] = nil
    vise.events.emit("vise.phone_clone.released", { app = req.key, stock = stock })
    dequeue(req, false, nil, stock, tostring(if ok then err else id))
    return true
end

function Pool.request(opts)
    hear_claims()
    if type(opts) ~= "table" or type(opts.key) ~= "string" or S.pending_keys[opts.key] then
        return false
    end
    local req = {
        key = opts.key,
        name = opts.name or opts.key,
        label = opts.label or opts.key,
        icon_key = opts.icon_key,
        saved_stock = opts.saved_stock,
        fallback_stock = opts.fallback_stock,
        on_done = opts.on_done,
    }
    table.insert(S.pending, req)
    S.pending_keys[req.key] = true
    return true
end

function Pool.pump(dt)
    hear_claims()
    S.scan_at -= dt or 0.0
    if S.scan_at > 0 then return end
    S.scan_at = 0.25
    while #S.pending > 0 do
        if not try_head() then break end
    end
end

--- The label hash of a stock screen (known or learned from scans), or nil.
function Pool.label_hash_for(stock)
    if type(stock) ~= "number" then return nil end
    return S.labels[stock]
end

function Pool.stock_for(key)
    for stock, owner in pairs(S.claims) do
        if owner == key then return stock end
    end
    return nil
end

function Pool.release(key, stock)
    hear_claims()
    local sid = stock or Pool.stock_for(key)
    if type(sid) == "number" and S.claims[sid] == key then
        S.claims[sid] = nil
        vise.events.emit("vise.phone_clone.released", { app = key, stock = sid })
    end
end

hear_claims()
return Pool
