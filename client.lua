-- Races, the client's half: the prompts at the race blips, the menu, holding the car
-- on the grid, noticing each checkpoint and telling the server when it was
-- passed, on the server's clock (Timer.server()), a missed one or driving the
-- wrong way, and what the page shows. The server times the zones.

local C = CONFIG
local DRIVER = -1

local byId = {}
for _, t in ipairs(TRACKS) do byId[t.id] = t end

local state, stateAt = {}, 0   -- what the server last said is being set up, and when
local race                     -- the race we are in
local menu = false             -- the menu is open
local blips = {}

local function send(kind, data)
    data = data or {}
    data.type = kind
    UI.send(data)
end

-- What the player's game measures in; metres when it can't be told.
local function metric()
    local ok, is = pcall(MISC.ShouldUseMetricMeasurements)
    return not ok or is ~= false
end

local function dist(a, b)
    return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 + (a.z - b.z) ^ 2)
end

-- The server's clock. Until clock sync has an estimate, the local clock with
-- the offset the server's message gave.
local function now()
    return Timer.server() or (race and Timer.now() + race.offset)
end

-- Our ped, and the vehicle we are at the wheel of, if any.
local function me()
    local ped = PLAYER.PlayerPedId()
    if ped == 0 or not PED.IsPedInAnyVehicle(ped, false, false, false) then return ped end
    local car = PED.GetVehiclePedIsUsing(ped, false)
    if car and car ~= 0 and VEHICLE.GetPedInVehicleSeat(car, DRIVER) == ped then return ped, car end
    return ped
end

-- Map marks -------------------------------------------------------------------

-- Two blips, made once, then moved and hidden: a mod can't take a blip off the
-- map (REMOVE_BLIP wants a pointer, and _CLEAR_BLIP leaves the blip there).
local HIDDEN = Hash.joaat("blip_modifier_hidden")
local warned = false
local hidden = {}
local function hide(i, on)
    if not blips[i] or (hidden[i] or false) == on then return end
    hidden[i] = on
    pcall(on and MAP.BlipAddModifier or MAP.BlipRemoveModifier, blips[i], HIDDEN)
end

local function mark(i, at)
    if not at then return hide(i, true) end
    hide(i, false)
    at = { x = at.x, y = at.y, z = at.z }
    local ok, b
    if blips[i] then
        ok, b = pcall(HUD.SetBlipCoords, blips[i], at)
        if ok and b ~= false then return end
    else
        ok, b = pcall(MAP.BlipAddForCoords, Hash.joaat(C.blipStyle), at)
        if ok and b and b ~= 0 then
            blips[i] = b
            return
        end
    end
    if not warned then
        warned = true
        Log.warn("races: couldn't mark the map: " .. tostring(b))
    end
end

local function checkpoint(index)
    local cps = race.track.checkpoints
    return index <= race.total and cps[(index - 1) % #cps + 1] or nil
end

-- Where races are set up, once found: { x, y, z, tracks = { id -> true } }.
local venues

local function venueFor(id)
    for _, v in ipairs(venues or {}) do
        if v.tracks[id] then return v end
    end
end

-- The next two checkpoints in a race, else where one is being set up. The
-- venues themselves have the game's own blips.
local function markMap()
    mark(1, race and checkpoint(race.next) or not race and state.track and venueFor(state.id) or nil)
    mark(2, race and checkpoint(race.next + 1) or nil)
end

-- The track's barriers ---------------------------------------------------------

-- The game keeps a set of barriers for many tracks and swaps them with map
-- states, as its own race script does. Everyone swaps, racing or not: a car
-- would otherwise be seen driving through a barrier. Ids are signed here.
local function signed(n) return n >= 0x80000000 and n - 0x100000000 or n end
local ME = signed(Hash.joaat("ugc_races"))
local PRIORITY = 3000                  -- what the game's races ask with
local SETTLE, GIVE_UP = 500, 7000      -- ms

local dressed                          -- the id of the track whose barriers are out
local dressing                         -- { at, failed }: until the game has swapped them

-- What the map states a track asks for are now, and what it wants them to be.
local function states(track)
    local is, want = {}, {}
    for i, s in ipairs(track.states) do
        is[i] = ("%08X"):format((_UNNAMED.GetActiveMapState(signed(s[1])) or 0) & 0xFFFFFFFF)
        want[i] = ("%08X"):format(s[2])
    end
    return table.concat(is, " "), table.concat(want, " ")
end

local function dress(id)
    local track, was = byId[id], byId[dressed]
    id = track and id
    if id == dressed then return end
    dressed, dressing = id, nil
    local ok, err = pcall(function()
        -- Not forced: the game puts its own back when it suits.
        for _, s in ipairs(was and was.states or {}) do _UNNAMED.RemoveMapStateRequest(ME, signed(s[1]), true) end
        if not track or #track.states == 0 then return end
        Log.info(("races: barriers for %s, from %s"):format(track.name, (states(track))))
        for _, s in ipairs(track.states) do
            _UNNAMED.AddMapStateRequest(ME, signed(s[1]), signed(s[2]), PRIORITY, true, false, 0.0, 0)
        end
        dressing = { at = Timer.now() }
    end)
    if not ok then Log.warn("races: couldn't change the barriers: " .. tostring(err)) end
end

-- Has the game swap them now, in sight or not, until it has.
local function dressTick(t)
    local d = dressing
    if not d then return end
    _UNNAMED.N_0xB3F14DF572966FCA()        -- _FORCE_MAP_STATE_CHANGES_THIS_FRAME
    if t - d.at < SETTLE then return end   -- the requests are queued first
    local waiting = false
    for _, s in ipairs(byId[dressed].states) do    -- _HAS_MAP_STATE_PENDING_CHANGE
        waiting = _UNNAMED.N_0x6D433D5A67282592(s[1], true) == true or waiting
    end
    if waiting and t - d.at < GIVE_UP then return end
    dressing = nil
    local is, want = states(byId[dressed])
    if waiting or is ~= want then
        Log.warn(("races: barriers are %s, not %s, after %d ms%s"):format(is, want, t - d.at, waiting and ", still changing" or ""))
    else
        Log.info(("races: barriers are out: %s, after %d ms"):format(is, t - d.at))
    end
end

-- Prompts ----------------------------------------------------------------------

-- E, on foot and in a vehicle: the game hides a prompt on an input the player's
-- controls don't use at the time, so the next is tried.
local INPUTS = { "INPUT_CONTEXT", "INPUT_SCRIPT_PAD_RIGHT", "INPUT_CONTEXT_SECONDARY", "INPUT_PICKUP" }
local OFF = 12
local TAP, HOLD = 300, 1000    -- ms: E let go sooner was a tap; held this long, a hold

local input = 1
local prompts = {}             -- "tap" and "hold" -> { text, use, id, at }
local since, eaten = nil, true -- when E went down; it has done its thing until it is let go
Commands.register { name = "raceskey", help = "The E key at the race start", key = "E", run = function() end }

local function make(kind, p)
    p.at = Timer.now()
    local ok, id = pcall(Prompts.create, p.text, INPUTS[input], kind == "hold" and { hold = true } or {})
    p.id = ok and id or nil
    if not ok and not p.failed then
        p.failed = true
        Log.warn("races: no prompt: " .. tostring(id))
    end
end

local function drop(kind)
    local p = prompts[kind]
    if p and p.id then pcall(Prompts.delete, p.id) end
    prompts[kind] = nil
end

local function show(want)
    for _, kind in ipairs { "tap", "hold" } do
        local p, to = prompts[kind], want[kind]
        if p and (not to or to.text ~= p.text) then
            drop(kind)
            p = nil
        end
        if to and not p then
            p = { text = to.text }
            prompts[kind] = p
            make(kind, p)
        end
        if p then
            p.use = to.use
            if p.id and Timer.now() - p.at > 200 and Prompts.hidden(p.id) == OFF and input < #INPUTS then
                input = input + 1
                for k, other in pairs(prompts) do
                    if other.id then pcall(Prompts.delete, other.id) end
                    make(k, other)
                end
            end
        end
    end
end

local function keys(t)
    local tap, hold = prompts.tap, prompts.hold
    if not tap and not hold then
        since, eaten = nil, true
        return
    end
    PAD.SetInputExclusive(0, Hash.joaat(INPUTS[input]))
    local down = Commands.held("raceskey") or PAD.IsControlPressed(0, Hash.joaat(INPUTS[input])) == true
    if not down then
        local tapped = since and not eaten and t - since <= TAP
        since, eaten = nil, false
        if tapped and tap then tap.use() end
    elseif not eaten then
        since = since or t
        if not hold and tap then
            eaten = true
            tap.use()
        elseif hold and t - since >= HOLD then
            eaten = true
            hold.use()
        end
    end
end

-- The menu ----------------------------------------------------------------------

local function closeMenu()
    if not menu then return end
    menu = false
    UI.focus(false)
    send("menu", { open = false })
end

local function openMenu(venue)
    menu = true
    local list = {}
    for _, t in ipairs(TRACKS) do
        if venue.tracks[t.id] then list[#list + 1] = { id = t.id, name = t.name, length = t.length, laps = t.laps, oneway = t.oneway, checkpoints = #t.checkpoints } end
    end
    send("menu", { open = true, tracks = list, maxLaps = C.maxLaps, metric = metric() })
    UI.focus(true)
end

Events.on("ui:message", function(_, m)
    if type(m) ~= "table" then return end
    if m.type == "close" then
        closeMenu()
    elseif m.type == "host" and menu and byId[m.track] then
        closeMenu()
        Net.toServer("races:host", m.track, math.floor(tonumber(m.laps) or 1))
    elseif m.type == "best" and byId[m.track] then
        Net.toServer("races:best", m.track, math.floor(tonumber(m.laps) or 1))
    end
end)

Events.on("races:best", function(_, b) send("best", b) end)

-- The venues --------------------------------------------------------------------

-- The game has its race blips in a table of places. The native that says where
-- one is can't be used from a mod (its answer is typed as an entity), but the
-- one that names the closest place of a kind within a radius can: asked with
-- different radii from three points, it gives the spot.
local FAR = 6000                   -- metres: further than any of them is from where we ask
local asked = 0
local function closest(x, y, z, r, kind)
    asked = asked + 1
    if asked % 40 == 0 then Thread.sleep(0) end
    return _UNNAMED.N_0x19AE747E17A5C889({ x = x, y = y, z = z }, r + 0.0, signed(kind)) & 0xFFFFFFFF
end

-- The middle of the part of a square each place is the closest to.
local function scan(kind, cx, cy, z, reach, step)
    local seen = {}
    for x = cx - reach, cx + reach, step do
        for y = cy - reach, cy + reach, step do
            local id = closest(x, y, z, FAR, kind)
            local s = seen[id] or { x = 0, y = 0, n = 0 }
            s.x, s.y, s.n = s.x + x, s.y + y, s.n + 1
            seen[id] = s
        end
    end
    return seen
end

local function range(x, y, z, kind, place)
    if closest(x, y, z, FAR, kind) ~= place then return end
    local lo, hi = 0, FAR
    for _ = 1, 32 do
        local r = (lo + hi) / 2
        if closest(x, y, z, r, kind) == place then hi = r else lo = r end
    end
    return hi
end

local function pinpoint(kind, place, x, y, z)
    for _ = 1, 4 do                -- closer in, the answer is finer
        local d = range(x, y, z, kind, place)
        if not d then return end
        local to = {}
        for i, way in ipairs { { 1, 0 }, { 0, 1 } } do
            for _, s in ipairs { 5, -5 } do
                local e = not to[i] and range(x + way[1] * s, y + way[2] * s, z, kind, place)
                if e then to[i] = (d * d - e * e + s * s) / (2 * s) end
            end
        end
        if not to[1] or not to[2] then return end
        x, y = x + to[1], y + to[2]
    end
    local d = range(x, y, z, kind, place)
    return d and d < 100 and { x = x, y = y, z = z } or nil    -- what is left is height
end

-- Looks for one start: near the grids of its tracks, then further out.
local function find(v, kinds)
    for _, area in ipairs { { 480, 80 }, { 3000, 300 } } do
        for _, id in ipairs(v.tracks) do
            local g = byId[id].grid[1]
            for _, kind in ipairs(kinds) do
                if kind ~= 0 then
                    local s = scan(kind, g.x, g.y, g.z, area[1], area[2])[v.place]
                    local at = s and pinpoint(kind, v.place, s.x / s.n, s.y / s.n, g.z)
                    if at then return at end
                end
            end
        end
    end
end

local function addVenue(at, ids)
    local v = { x = at.x, y = at.y, z = at.z, tracks = {} }
    for _, id in ipairs(ids) do v.tracks[id] = true end
    venues[#venues + 1] = v
    Log.info(("races: a start at %.1f, %.1f for %s"):format(v.x, v.y, table.concat(ids, ", ")))
    markMap()
end

local function placeKinds()
    local kinds = {}
    for _, p in ipairs(Progress.places()) do kinds[p.hash] = { p.category, p.parent, p.grandparent, p.hash } end
    return kinds
end

-- Each can be used as soon as it is found. One that isn't has its tracks
-- raced from their own grids instead.
local function lookForVenues()
    venues = {}
    local left, why = {}, nil
    for i, v in ipairs(C.venues) do left[i] = v end
    for try = 1, 10 do             -- the places may not be loaded yet
        local ok, kinds = pcall(placeKinds)
        why = ok and "not found" or tostring(kinds)
        for i = #left, 1, -1 do
            local v = left[i]
            if ok and kinds[v.place] then
                local fine, at = pcall(find, v, kinds[v.place])
                if fine and at then
                    addVenue(at, v.tracks)
                    table.remove(left, i)
                elseif not fine then
                    why = tostring(at)
                elseif try > 1 then     -- it is loaded, and isn't where we look
                    left[i].gone = true
                end
            end
        end
        local more = false
        for _, v in ipairs(left) do more = more or not v.gone end
        if not more then break end
        Thread.sleep(3000)
    end
    for _, v in ipairs(left) do
        Log.warn(("races: the game's race blip %08X: %s, so its races start at their grids"):format(v.place, why))
        local groups = {}          -- grids close together are one start
        for _, id in ipairs(v.tracks) do
            local g, into = byId[id].grid[1], nil
            for _, o in ipairs(groups) do
                if dist(o.at, g) <= C.radius then into = into or o end
            end
            if into then into.ids[#into.ids + 1] = id else groups[#groups + 1] = { at = g, ids = { id } } end
        end
        for _, g in ipairs(groups) do addVenue(g.at, g.ids) end
    end
end

-- At a race start ----------------------------------------------------------------

local function ours()
    for _, id in ipairs(state.ids or {}) do
        if id == state.you then return true end
    end
    return false
end

-- The line of text at the race start: kind is "free", "foot", "open" or "on".
local hub
local function hint(kind, data)
    data = data or {}
    local key = kind and kind .. "|" .. tostring(data.lap) .. "|" .. tostring(data.closes) .. "|" .. tostring(data.full) .. "|" .. tostring(data.away)
    if key == hub then return end
    hub = key
    data.kind = kind or false
    data.closesIn = data.closes and math.max(0, data.closes - Timer.now()) or nil
    send("hub", data)
end

local function atHub(ped, car)
    local pos = ENTITY.GetEntityCoords(ped, true)
    local venue
    for _, v in ipairs(venues or {}) do
        local d = math.sqrt((pos.x - v.x) ^ 2 + (pos.y - v.y) ^ 2)
        if d <= C.radius and (not venue or d < venue.d) then venue = { v = v, d = d } end
    end
    venue = venue and venue.v
    if not venue then
        closeMenu()
        hint(nil)
        return {}
    end
    if menu then
        hint(nil)
        if state.track or state.racing then closeMenu() end
        return {}
    end
    if state.racing then
        hint("on", { track = state.racing, id = state.on, laps = state.laps, lap = state.lap })
        return {}
    elseif state.track then
        if ours() then
            hint(nil)   -- the panel says it all
            local leave = { text = "Leave", use = function() Net.toServer("races:leave") end }
            if state.host == state.you then
                return { tap = { text = "Start", use = function() Net.toServer("races:go") end }, hold = leave }
            end
            return { hold = leave }
        end
        hint("open", { track = state.track, id = state.id, laps = state.laps, closes = stateAt + state.closesIn, full = state.full or false, away = not venue.tracks[state.id] })
        if car and not state.full and venue.tracks[state.id] then
            return { tap = { text = "Join", use = function() Net.toServer("races:join") end } }
        end
        return {}
    end
    if not car then
        hint("foot")
        return {}
    end
    hint("free")
    return { tap = { text = "Race", use = function() openMenu(venue) end } }
end

-- The panel of the race being set up, for those in it.
local function lobby()
    if not state.track or not ours() then return send("lobby", { open = false }) end
    local track, racers = byId[state.id], {}
    for i, id in ipairs(state.ids) do
        racers[i] = { name = state.racers[i], host = id == state.host, me = id == state.you }
    end
    send("lobby", {
        open = true, track = state.track, id = state.id, laps = state.laps, length = track and track.length,
        racers = racers, places = state.places, closesIn = state.closesIn, metric = metric(),
    })
end

Events.on("races:state", function(_, s)
    state, stateAt = s, Timer.now()
    dress(s.on)
    markMap()
    lobby()
end)

-- The race ----------------------------------------------------------------------

local function release()
    local held = race and race.held
    if held then
        race.held = nil
        local ok, err = pcall(ENTITY.FreezeEntityPosition, held, false)
        if not ok then Log.warn("races: couldn't let the car go: " .. tostring(err)) end
    end
end

local function stop()
    release()
    race = nil
    send("gate", { on = false })
    markMap()
end

local PEDALS = { Hash.joaat("INPUT_VEH_ACCELERATE"), Hash.joaat("INPUT_VEH_BRAKE") }

-- Holds the car from the moment the server has put it in its place. Until then
-- the pedals are off, so nobody drives off it first. Held again every frame:
-- when the server moves a player far, the game client holds them itself and
-- lets go once the ground is there, which would undo ours.
local function grid(r, t, car)
    if r.held and car and car ~= r.held then release() end    -- another car
    if not r.held then
        for _, pedal in ipairs(PEDALS) do PAD.DisableControlAction(0, pedal, true) end
        if not car or t < r.startAt - C.countdown + C.dressing then return end
        if dist(ENTITY.GetEntityCoords(car, true), r.track.grid[r.slot]) > 6 then return end
        r.held, r.heldAt = car, t
    elseif r.heldAt and t - r.heldAt >= 700 then
        r.heldAt = nil
        -- Down on its wheels, and held again before the game moves it.
        ENTITY.FreezeEntityPosition(r.held, false)
        pcall(VEHICLE.SetVehicleOnGroundProperly, r.held, false, 0, false)
    end
    ENTITY.FreezeEntityPosition(r.held, true)
end

-- A gate on the screen: each post's foot and top, or false for one out of view.
local function post(at)
    local a, x, y = GRAPHICS.GetScreenCoordFromWorldCoord({ x = at[1], y = at[2], z = at[3] })
    local b, x2, y2 = GRAPHICS.GetScreenCoordFromWorldCoord({ x = at[1], y = at[2], z = at[3] + 5 })
    return a and b and { x, y, x2, y2 } or false
end

local function posts(cp) return { a = post(cp.a), b = post(cp.b) } end

-- The way the track runs at a point of its line, one long.
local function along(track, i)
    local line = track.line
    local n = #line // 2
    local a, b = (i - 2) % n, i % n
    if track.oneway then a, b = math.max(i - 2, 0), math.min(i, n - 1) end
    local x, y = line[2 * b + 1] - line[2 * a + 1], line[2 * b + 2] - line[2 * a + 2]
    local d = math.max(0.01, math.sqrt(x * x + y * y))
    return x / d, y / d
end

local NEAR = 60            -- metres: driving past a gate this close misses it
local WRONG_AFTER = 1500   -- ms

-- A twisty track can run past its next gate, or the one after, on the way to
-- it: how close to this one still counts as missing it, and whether being at
-- the one after does.
local function around(r, cp)
    local track, after = r.track, checkpoint(r.next + 1)
    local line, cps = track.line, track.checkpoints
    local n = #line // 2
    local i = r.next == 1 and track.oneway and 1 or cps[(r.next - 2) % #cps + 1].at
    local ux, uy = along(track, cp.at)
    r.near, r.skip = NEAR, after ~= nil
    while i ~= cp.at do
        local x, y = line[2 * i - 1], line[2 * i]
        local d = math.sqrt((x - cp.x) ^ 2 + (y - cp.y) ^ 2)
        if (x - cp.x) * ux + (y - cp.y) * uy > 0 then r.near = math.min(r.near, math.max(cp.r + 3, d - 12)) end
        if after and (x - after.x) ^ 2 + (y - after.y) ^ 2 < (after.r + 12) ^ 2 then r.skip = false end
        i = i % n + 1
    end
    r.around = r.next
end

-- Past the gate without going through it. Going back behind it ends that.
local function missedIt(r, cp, pos, d)
    if r.around ~= r.next then around(r, cp) end
    if d > r.near then
        r.side = nil
    else
        local x, y = along(r.track, cp.at)
        local side = (pos.x - cp.x) * x + (pos.y - cp.y) * y
        if side < 0 then
            r.missed = false
        elseif r.side and r.side < 0 then
            r.missed = true
        end
        r.side = side
    end
    local after = checkpoint(r.next + 1)
    if r.skip and after and dist(pos, after) <= after.r then r.missed = true end
    return r.missed
end

-- Against the track for a while, on the part between the last gate and the next.
local function wrongWay(r, cp, pos, t)
    if not r.wrongFrom or t - r.wrongFrom.t >= 250 then
        local from = r.wrongFrom
        r.wrongFrom = { t = t, x = pos.x, y = pos.y }
        if not from then return false end
        local line, cps = r.track.line, r.track.checkpoints
        local n = #line // 2
        local i, best, where = cps[(r.next - 2) % #cps + 1].at, math.huge, nil
        if r.next == 1 and r.track.oneway then i = 1 end
        for _ = 1, n do
            local d = (line[2 * i - 1] - pos.x) ^ 2 + (line[2 * i] - pos.y) ^ 2
            if d < best then best, where = d, i end
            if i == cp.at then break end
            i = i % n + 1
        end
        local s = (t - from.t) / 1000
        local vx, vy = (pos.x - from.x) / s, (pos.y - from.y) / s
        local speed = math.sqrt(vx * vx + vy * vy)
        local x, y = along(r.track, where)
        local with = speed > 0 and (vx * x + vy * y) / speed or 0
        if best > NEAR ^ 2 or with > 0 and speed > 2 then
            r.wrongAt = nil
        elseif speed > 6 and with < -0.5 then
            r.wrongAt = r.wrongAt or t
        end
    end
    return r.wrongAt ~= nil and t - r.wrongAt >= WRONG_AFTER
end

local function gate(r, cp, pos, d, body, t)
    local g, after = posts(cp), checkpoint(r.next + 1)
    local warn = missedIt(r, cp, pos, d) and "missed" or wrongWay(r, cp, pos, t) and "wrong" or false
    -- Which way it is, from the car's nose: 0 ahead, clockwise, radians.
    local to = ENTITY.GetOffsetFromEntityGivenWorldCoords(body, { x = cp.x, y = cp.y, z = cp.z })
    send("gate", {
        on = true, a = g.a, b = g.b, last = r.next == r.total,
        after = after and posts(after) or false, afterLast = r.next + 1 == r.total,
        warn = warn, metres = math.floor(d), turn = math.atan(to.x, to.y), speed = ENTITY.GetEntitySpeed(body),
    })
end

local function drive(r, t)
    local ped, car = me()
    local body = car or ped
    if body == 0 then return end
    local pos = ENTITY.GetEntityCoords(body, true)
    if not r.started then
        if t < r.startAt then return grid(r, t, car) end
        r.started = true
        Log.info(("races: go, %.1f m from the grid slot, %s"):format(
            dist(pos, r.track.grid[r.slot]), r.held and "held until now" or "not held"))
        release()
    end
    local cp = checkpoint(r.next)
    if not cp then return end
    local d = dist(pos, cp)
    if d <= cp.r then
        -- When it crossed in, between the last tick and this one.
        local at = t
        if r.lastPos then
            local d0 = dist(r.lastPos, cp)
            if d0 > cp.r then at = r.lastAt + (t - r.lastAt) * (d0 - cp.r) / (d0 - d) end
        end
        Net.toServer("races:checkpoint", r.id, r.next, math.floor(at))
        r.next = r.next + 1
        r.missed, r.side, r.wrongAt = false, nil, nil
        local per = #r.track.checkpoints
        send("checkpoint", {
            passed = r.next - 1, total = r.total, lap = math.min(r.laps, (r.next - 1) // per + 1),
            at = math.floor(at - r.startAt),
        })
        markMap()
        cp = checkpoint(r.next)
        if not cp then
            send("gate", { on = false })
            return
        end
        d = dist(pos, cp)
    end
    r.lastPos, r.lastAt = pos, t
    gate(r, cp, pos, d, body, t)
end

-- When the results go away, or nil when they aren't up.
local resultsEnd
local function closeResults()
    if not resultsEnd then return end
    resultsEnd = nil
    send("results", { open = false })
end

Events.on("races:start", function(_, s)
    local track = byId[s.track]
    if not track then return end
    closeMenu()
    closeResults()
    hint(nil)
    if race then stop() end
    race = {
        id = s.race, track = track, laps = s.laps, total = s.laps * #track.checkpoints, slot = s.slot,
        startAt = s.startAt, next = 1, me = s.you, offset = s.startAt - s.startIn - Timer.now(),
    }
    -- Which way we face, for when the server puts us back here.
    local ped, car = me()
    if ped ~= 0 then Net.toServer("races:facing", s.race, ENTITY.GetEntityHeading(car or ped)) end
    markMap()
    send("start", {
        track = track.name, id = track.id, length = track.length, laps = s.laps, racers = s.racers, slot = s.slot,
        me = s.you, total = race.total, zones = track.zones, metric = metric(),
        startIn = race.startAt - now(),
    })
    Log.info(("races: %s, %d laps, %d racers"):format(track.name, s.laps, #s.racers))
end)

Events.on("races:standings", function(_, s)
    if race and race.id == s.race then
        send("standings", { rows = s.rows, me = race.me, elapsed = now() - race.startAt, endsIn = s.endsIn })
    end
end)

Events.on("races:zone", function(_, z)
    if race and race.id == z.race then send("zone", z) end
end)

Events.on("races:finished", function(_, f)
    if race and race.id == f.race then
        f.me = f.id == race.me
        send("finished", f)
    end
end)

Events.on("races:out", function(_, o)
    if race and race.id == o.race then
        send("out", { name = o.name, why = o.why, me = o.id == race.me })
    end
end)

Events.on("races:over", function(_, o)
    if race and race.id == o.race then
        o.me = race.me
        o.closesIn = C.results
        send("over", o)
        resultsEnd = Timer.now() + C.results
        stop()
    end
end)

-- Giving up is known here at once: the server says no more about the race.
Events.on("races:left", function()
    send("left")
    if race then stop() end
end)

-- Each frame -----------------------------------------------------------------------

local function tick(t)
    local ok, err = pcall(dressTick, t)
    if not ok then
        dressing = nil
        Log.warn("races: couldn't finish changing the barriers: " .. tostring(err))
    end
    if race then
        show({})
        return drive(race, now())
    end
    local ped, car = me()
    if resultsEnd and t >= resultsEnd then closeResults() end
    if ped == 0 then return show({}) end
    local want = atHub(ped, car)
    if resultsEnd and not menu then want = { tap = { text = "Close", use = closeResults } } end
    show(want)
    keys(t)
end

Events.on("resource:stopping", function()
    release()
    race, state = nil, {}
    markMap()
    dress(nil)
end)

UI.open("ui/races.html")
Net.toServer("races:hello")

Thread.spawn(function()
    local last
    while true do
        local ok, err = pcall(tick, Timer.now())
        if not ok and tostring(err) ~= last then
            last = tostring(err)
            Log.warn("races: " .. last)
        end
        Thread.sleep(0)
    end
end)

Thread.spawn(lookForVenues)

-- For tests/run.lua only.
if RACES_TEST then RACES_TEST.clientTick, RACES_TEST.look = tick, lookForVenues end
