-- Both halves against a fake game: lua tests/run.lua   (Lua 5.4, from the mod's folder)
-- One server and two or more clients, whose cars drive the real tracks.
local function check(c, m) if not c then error("FAIL: " .. m, 2) end print("ok  " .. m) end
local function copy(v)
    if type(v) ~= "table" then return v end
    local o = {}
    for k, x in pairs(v) do o[k] = copy(x) end
    return o
end

local clock, OFFSET = 100000, 5000      -- the clients' clocks are behind the server's
local server = { on = {}, exposed = {}, store = {} }
local clients = {}
local queue = {}
local down = {}                          -- player -> E is down

local function env(side)
    local e = setmetatable({ RACES_TEST = {} }, { __index = _G })
    e.Json = { encode = copy, decode = copy }
    e.Hash = { joaat = function(n) return n == "ugc_races" and 0xF0000001 or n end }
    e.Log = { info = function() end, warn = function(t) error("warned: " .. t) end }
    e.Thread = { spawn = function() end, sleep = function() end }
    side.commands = {}
    e.Commands = { register = function(c) side.commands[c.name] = c end, held = function() return down[side.id] or false end }
    return e
end

local function load(e, files)
    for _, f in ipairs(files) do assert(loadfile(f, "t", e))() end
end

do
    local e = env(server)
    e.Timer = { now = function() return clock end }
    e.Storage = { get = function(k) return server.store[k] end, set = function(k, v) server.store[k] = v end }
    e.Net = {
        expose = function(n, o) server.exposed[n] = o or {} end,
        toClient = function(p, n, ...) queue[#queue + 1] = { p, n, copy { ... } } end,
    }
    e.Events = { on = function(n, f) server.on[n] = f end }
    e.Players = {
        name = function(p) return clients[p] and "P" .. p end,
        identity = function(p) return "id" .. p end,
        position = function(p) return clients[p] and copy(clients[p].pos) end,
        teleport = function(p, to) clients[p].pos = { x = to.x, y = to.y, z = to.z }; clients[p].heading = to.heading; clients[p].moved = true end,
    }
    load(e, { "config.lua", "tracks.lua", "server.lua" })
    server.env = e
end
local TRACKS, C = server.env.TRACKS, server.env.CONFIG

-- The game's race blips, one of another sort of place, and one of the same sort far off.
local PLACES = {
    [0xC36784C5] = { x = C.hub.x + 6.25, y = C.hub.y - 3.5, z = C.hub.z + 1.2 },
    [0xDA361677] = { x = C.hub.x + 140.5, y = C.hub.y + 160, z = C.hub.z },
    [0xB0205E37] = { x = C.hub.x - 71.3, y = C.hub.y - 82.6, z = C.hub.z - 2 },
    [0x73E22A37] = { x = C.hub.x + 900, y = C.hub.y, z = C.hub.z },
}
local function client(id, bare)
    local g = { id = id, on = {}, sent = {}, zones = {}, said = {}, prompts = {}, n = 0, marks = 0, car = 500 + id, cars = {},
        pos = { x = C.hub.x, y = C.hub.y + id, z = C.hub.z } }
    clients[id] = g
    local e = env(g)
    g.env = e
    e.Timer = { now = function() return clock - OFFSET end, server = function() return clock end }
    e.Net = { toServer = function(n, ...)
        local x = assert(server.exposed[n], n .. " isn't exposed")
        assert(#(x.args or {}) == select("#", ...), n .. ": arguments")
        server.on[n]({ source = id }, ...)
    end }
    e.Events = { on = function(n, f) g.on[n] = f end, emit = function(_, m) g.said[#g.said + 1] = m.text end }
    e.UI = { open = function() end, focus = function(f) g.focus = f end, send = function(d) g.sent[d.type] = copy(d); if d.type == "zone" then g.zones[#g.zones + 1] = copy(d) end end }
    e.PLAYER = { PlayerPedId = function() return id end }
    e.PED = { IsPedInAnyVehicle = function() return g.car ~= nil end, GetVehiclePedIsUsing = function() return g.car or 0 end }
    e.VEHICLE = { GetPedInVehicleSeat = function() return g.passenger and 99 or id end, SetVehicleOnGroundProperly = function() end }
    e.MISC = { ShouldUseMetricMeasurements = function() return id ~= 2 end }
    e.ENTITY = {
        GetEntityCoords = function() return copy(g.pos) end,
        GetEntitySpeed = function() return 50 end,
        FreezeEntityPosition = function(car, on) g.cars[car] = on; if car == g.car then g.frozen = on end end,
        GetOffsetFromEntityGivenWorldCoords = function(_, p) return { x = p.x - g.pos.x, y = p.y - g.pos.y, z = 0 } end,
    }
    e.GRAPHICS = { GetScreenCoordFromWorldCoord = function() return true, 0.5, 0.5 end }
    g.blips = {}
    e.MAP = {
        BlipAddForCoords = function(_, at) g.blips[#g.blips + 1] = copy(at); return #g.blips end,
        BlipAddModifier = function(b, m) assert(m == "blip_modifier_hidden"); g.blips[b].hidden = true end,
        BlipRemoveModifier = function(b) g.blips[b].hidden = nil end,
    }
    e.Progress = { places = function()
        local out = {}
        for h in pairs(PLACES) do out[#out + 1] = { hash = h, category = 0x90000001, parent = 7, grandparent = 0 } end
        return out
    end }
    e.HUD = { SetBlipCoords = function(b, at) assert(g.blips[b]); at = copy(at); at.hidden = g.blips[b].hidden; g.blips[b] = at; return true end }
    g.map, g.asked = {}, {}
    local function s32(n) assert(math.type(n) == "integer" and n >= -0x80000000 and n < 0x80000000, "not signed: " .. n) end
    e._UNNAMED = {
        AddMapStateRequest = function(who, key, value, ...)
            s32(who) s32(key) s32(value)
            assert(select("#", ...) == 5)
            g.asked[key] = value
        end,
        RemoveMapStateRequest = function(_, key) s32(key); g.asked[key] = nil; g.map[key] = nil end,
        GetActiveMapState = function(key) s32(key); return (g.map[key] or 0) & 0xFFFFFFFF end,
        N_0xB3F14DF572966FCA = function() for k, v in pairs(g.asked) do g.map[k] = v end end,
        N_0x6D433D5A67282592 = function(key)
            assert(key >= 0)
            key = key >= 0x80000000 and key - 0x100000000 or key
            return g.asked[key] ~= g.map[key]
        end,
        N_0x19AE747E17A5C889 = function(at, r, kind)
            s32(kind)
            if kind ~= 0x90000001 - 0x100000000 then return 0 end
            local best, id = r, 0
            for h, p in pairs(PLACES) do
                local d = math.sqrt((p.x - at.x) ^ 2 + (p.y - at.y) ^ 2 + (p.z - at.z) ^ 2)
                if d <= best then best, id = d, h end
            end
            return id >= 0x80000000 and id - 0x100000000 or id
        end,
    }
    e.PAD = { DisableControlAction = function() g.pedals = clock end, SetInputExclusive = function() end, IsControlPressed = function() return false end }
    e.Prompts = {
        create = function(t) g.n = g.n + 1; g.prompts[g.n] = t; return g.n end,
        delete = function(i) g.prompts[i] = nil end, hidden = function() end,
    }
    load(e, { "config.lua", "tracks.lua", "client.lua" })
    g.tick = e.RACES_TEST.clientTick
    if not bare then e.RACES_TEST.look() end
    return g
end

local serverAt = 0
local function step(ms)
    for _ = 1, math.ceil(ms / 20) do
        clock = clock + 20
        if clock - serverAt >= 500 then serverAt = clock; server.env.RACES_TEST.serverTick(clock) end
        local q = queue
        queue = {}
        for _, m in ipairs(q) do
            local g = clients[m[1]]
            if g and m[2] == "chat:add" then g.said[#g.said + 1] = m[3][1].text end
            if g and g.on[m[2]] then g.on[m[2]]({}, table.unpack(m[3])) end
        end
        for _, g in pairs(clients) do
            if g.drive then g.drive(g) end
            g.tick(clock - OFFSET)
        end
    end
end
local function press(id, ms) down[id] = true; step(ms or 100); down[id] = nil; step(100) end
local function labels(g) local o = {}; for _, t in pairs(g.prompts) do o[#o + 1] = t end; table.sort(o); return table.concat(o, ",") end

-- Drives checkpoint to checkpoint at this many metres a second, and stops at the end.
local function racer(speed, laps, track, skip)
    local at, total = 1, laps * #track.checkpoints
    return function(g)
        if g.frozen or not g.go or at > total then return end
        local cp = track.checkpoints[(at - 1) % #track.checkpoints + 1]
        local dx, dy, dz = cp.x - g.pos.x, cp.y - g.pos.y, cp.z - g.pos.z
        local d, s = math.sqrt(dx * dx + dy * dy + dz * dz), speed * 0.02
        if d <= s then
            g.pos = { x = cp.x, y = cp.y, z = cp.z }
            at = at + (skip and at == 2 and 2 or 1)
        else
            g.pos = { x = g.pos.x + dx / d * s, y = g.pos.y + dy / d * s, z = g.pos.z + dz / d * s }
        end
    end
end

-- The track data -----------------------------------------------------------------
check(#TRACKS == 10, "ten tracks")
for _, t in ipairs(TRACKS) do
    assert(#t.grid == 16 and #t.checkpoints >= 4, t.id)
    for i, a in ipairs(t.grid) do
        for j = i + 1, 16 do
            local b = t.grid[j]
            assert((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 > 36, t.id .. ": places " .. i .. " and " .. j .. " overlap")
        end
        -- Facing the front: each place is behind the last.
        if i > 2 then
            local p = t.grid[i - 2]
            local ahead = (p.x - a.x) * -math.sin(a.h) + (p.y - a.y) * math.cos(a.h)
            assert(ahead > 5, t.id .. ": place " .. i .. " faces the wrong way")
        end
    end
    for _, cp in ipairs(t.checkpoints) do
        for _, e in ipairs { cp.a, cp.b } do
            assert((cp.x - e[1]) ^ 2 + (cp.y - e[2]) ^ 2 < cp.r ^ 2, t.id .. ": a gate narrower than the track")
        end
    end
end
for i = 1, 10, 2 do assert(TRACKS[i].layout == TRACKS[i + 1].layout and TRACKS[i].layout ~= (TRACKS[i + 2] or {}).layout) end
for _, t in ipairs(TRACKS) do
    assert(#t.zones == 4 and t.zones[4] == #t.checkpoints, t.id .. ": four zones, the last to the start line")
    for z = 2, 4 do assert(t.zones[z] > t.zones[z - 1], t.id .. ": zones in order") end
end
check(true, "places are apart and face forwards, gates span the track")

-- Setting up -----------------------------------------------------------------------
local a, b = client(1), client(2)
step(200)
check(labels(a) == "Race", "Race is offered at the race blip")
check(#a.blips == 0, "with no mark of ours on it")
for place, id in pairs { [0xDA361677] = "c1r", [0xB0205E37] = "c5r" } do
    local at, was = PLACES[place], b.pos
    for _, far in ipairs { 33, 36.5 } do
        b.pos = { x = at.x + far * 0.6, y = at.y - far * 0.8, z = C.hub.z }
        step(100)
        assert(labels(b) == (far < 35 and "Race" or ""), ("%08X at %s m: %s"):format(place, far, labels(b)))
        if far < 35 then
            press(2)
            local ids = {}
            for _, t in ipairs(b.sent.menu.tracks) do ids[t.id] = true end
            assert(ids[id] and not ids.c1)
            b.on["ui:message"]({}, { type = "close" })
        end
    end
    b.pos = was
end
check(true, "and at the two others, each found to within 2 m, with circuits of their own")
b.car = nil
step(200)
check(labels(b) == "" and b.sent.hub.kind == "foot", "on foot: a hint, no prompt")
b.car, b.passenger = 502, true
step(100)
check(labels(b) == "", "a passenger isn't offered it")
b.passenger = nil
press(1)
check(a.focus == true and a.sent.menu.open and #a.sent.menu.tracks == 3, "E opens the menu")
a.on["ui:message"]({}, { type = "best", track = "c1", laps = 3 })
step(50)
check(#a.sent.best.rows == 0, "no best times yet")
a.on["ui:message"]({}, { type = "host", track = "c1", laps = 2 })
step(200)
check(a.focus == false and labels(a) == "Leave,Start", "the host can start or leave")
check(#b.blips == 1 and not b.blips[1].hidden and math.abs(b.blips[1].x - PLACES[0xC36784C5].x) < 0.5
    and math.abs(b.blips[1].y - PLACES[0xC36784C5].y) < 0.5, "a race being set up is marked on the map, right on the blip")
do
    local was, at = b.pos, PLACES[0xB0205E37]
    b.pos = { x = at.x, y = at.y, z = at.z }
    step(100)
    check(labels(b) == "" and b.sent.hub.away, "it can't be joined from another start")
    server.on["races:join"]({ source = 2 })
    check(#server.env.RACES_TEST.lobby().order == 1, "nor by asking the server")
    b.pos = was
    step(100)
end
check(labels(b) == "Join" and b.said[1]:find("P1 is setting up a race: Circuit 1, 2 laps"), "others are told, and can join")
press(2)
check(labels(b) == "Leave", "joined")
check(a.sent.lobby.open and #a.sent.lobby.racers == 2 and a.sent.lobby.racers[1].host and a.sent.lobby.racers[2].name == "P2"
    and b.sent.lobby.racers[2].me and b.sent.hub.kind == false, "both see who is in, in place of the hint")
press(2, 1200)
check(labels(b) == "Join" and not b.sent.lobby.open, "held E leaves")
press(2)

-- Racing ----------------------------------------------------------------------------
local c1 = TRACKS[1]
press(1)
local function layoutOf(g) return (g.map[0x9F4E7E44 - 0x100000000] or 0) & 0xFFFFFFFF, (g.map[0xEEB4FF18 - 0x100000000] or 0) & 0xFFFFFFFF, g.map[0x70EE08F6] end
check(layoutOf(a) == c1.layout and select(2, layoutOf(b)) == c1.layout and select(3, layoutOf(b)) == 0x639C4FFC, "the circuit's barriers are put out")
check(not a.moved, "before the cars are put on the grid")
check(clock - a.pedals <= 20, "and the pedals are off until then")
a.drive, b.drive = racer(50, 2, c1), racer(40, 2, c1)
a.go, b.go = true, true
step(2000)
local function off(g, slot) return math.sqrt((g.pos.x - slot.x) ^ 2 + (g.pos.y - slot.y) ^ 2) end
check(a.moved and b.moved and off(a, c1.grid[1]) <= 1 and off(b, c1.grid[2]) <= 1, "cars are put on the grid, and one at full throttle gets one frame at most")
step(1500)
check(a.frozen and b.frozen, "and held")
-- Moved over 50 m, the game client lets go of the car some 2 s later.
b.frozen, b.cars[b.car] = false, false
step(20)
check(b.frozen and off(b, c1.grid[2]) <= 2, "a car something else lets go of is held again at once")
b.car, b.frozen = 902, false
step(20)
check(b.frozen and b.cars[902] and not b.cars[502], "and so is another car they are in, and the first let go")
local x, bx = a.pos.x, b.pos.x
step(4500)
check(a.pos.x == x and b.pos.x == bx, "nobody moves before the start")
step(5000)
check(not a.frozen and not b.frozen and a.pos.x ~= x, "and all go together")
local late = client(3)
step(100)
check(labels(late) == "" and late.sent.hub.kind == "on" and late.sent.hub.track == "Circuit 1" and late.sent.hub.lap == 1, "nobody can set up a race during one")
step(20000)
check(a.sent.standings.rows[1].id == 1 and a.sent.standings.rows[2].id == 2, "the faster car leads")
local mine, theirs = a.sent.standings.rows, b.sent.standings.rows
check(mine[1].gap == nil and mine[2].gap > 0 and theirs[1].gap == -mine[2].gap, "each sees how far off the other is: " .. mine[2].gap .. " ms")
check(mine[2].x and a.sent.gate.after and not a.sent.gate.warn and a.sent.gate.turn and a.sent.gate.speed == 50, "both gates are drawn, with the way there and the speed, and no warning")
check(layoutOf(late) == c1.layout, "one who joins the server during it has the barriers too")
for _ = 1, 240 do if not a.sent.over then step(500) end end
check(next(a.map) == nil and next(late.map) == nil, "they are taken away after it")
local function unmarked(g) return #g.blips == 2 and g.blips[1].hidden and g.blips[2].hidden end
check(unmarked(a) and unmarked(b), "the marks leave the map after it")
check(late.sent.hub.kind ~= "on", "the hint is over too")
check(a.sent.finished.me ~= nil and b.sent.finished.me and b.sent.finished.place == 2 and b.sent.finished.behind.name == "P1", "a finisher hears their place and who won")
local res = a.sent.over
check(res and res.results[1].id == 1 and res.results[1].finished < res.results[2].finished, "both finish, in order")
local ideal = 0
do
    local p = c1.grid[1]
    for i = 1, 8 do
        local q = c1.checkpoints[(i - 1) % 4 + 1]
        ideal = ideal + math.sqrt((p.x - q.x) ^ 2 + (p.y - q.y) ^ 2 + (p.z - q.z) ^ 2)
        p = q
    end
    ideal = (ideal - c1.checkpoints[4].r) / 50 * 1000
end
check(math.abs(res.results[1].finished - ideal) < 100, ("the time is right: %d ms, %.0f expected"):format(res.results[1].finished, ideal))
check(res.results[1].best and res.results[1].best * 2 <= res.results[1].finished and res.results[2].gap == res.results[2].finished - res.results[1].finished
    and res.record.new and res.record.name == "P1", "best laps, gaps and the new record are in the results")
check(#server.store.best_c1_2 == 2, "best times are kept")

-- Zones
do
    check(#a.zones == 8 and #b.zones == 8 and a.zones[5].zone == 1 and a.zones[5].lap == 2, "a time for each of the four zones, each lap")
    local sum, last = 0, 0
    for i, z in ipairs(a.zones) do sum = sum + z.ms; if i > 4 then last = last + z.ms end end
    check(sum == res.results[1].finished, "and they add up to the race: " .. sum .. " ms")
    check(not a.zones[1].gap and a.zones[5].gap == a.zones[5].ms - a.zones[1].ms, "the first lap has nothing to beat, the second has the first")
    check(not a.zones[1].first and a.zones[5].first and not a.zones[6].first and not b.zones[5].first, "fastest in the race, once someone else has been through")
    local f = a.sent.finished                 -- the last one said is P2's, so P1's from the results
    check(f.id == 2 and #f.zones == 4 and not f.zones[1].gap, "the finish has the best lap's zones")
    local lap = 0
    for _, z in ipairs(f.zones) do lap = lap + z.ms end
    check(lap == f.best, "which add up to that lap")
    local q = res.results[1].zones
    check(#q == 4 and q[2] == math.min(a.zones[2].ms, a.zones[6].ms) and q[1] < res.results[2].zones[1], "the results have everyone's best in each")
    check(server.store.zones_c1_id1[3] == math.min(a.zones[3].ms, a.zones[7].ms), "and they are kept for the next race")
    check(a.sent.start.metric == true and b.sent.start.metric == false and #a.sent.start.zones == 4, "each in the units their game uses")
end

-- Missing a checkpoint, and cheating --------------------------------------------------
for _, g in pairs(clients) do g.pos, g.go, g.drive = { x = C.hub.x, y = C.hub.y + g.id, z = C.hub.z }, nil, nil end
step(300)
check(labels(a) == "Close", "E closes the results")
press(1)
check(a.sent.results.open == false and labels(a) == "Race", "and the hub is open again")
step(C.results)
check(labels(b) == "Race", "they close by themselves too")
server.on["races:host"]({ source = 1 }, "c2", 1)
step(100)
server.on["races:go"]({ source = 2 })
step(100)
check(labels(a) == "Leave,Start", "only the host starts it")
press(1)
a.drive, a.go = racer(50, 1, TRACKS[3], true), true
step(15000)
server.on["races:checkpoint"]({ source = 1 }, 2, a.sent.standings.rows[1].passed + 1, clock)
step(60000)
check(not a.sent.over.track:find("2") and a.sent.standings.rows[1].passed == 2, "a missed checkpoint stops them there, and one claimed from afar is refused")
check(a.sent.gate.warn == "missed", "and they are told to turn back")
do  -- back behind it, then the right way, then the wrong way
    local line, cp = TRACKS[3].line, TRACKS[3].checkpoints[3]
    local function at(i) return { x = line[2 * i - 1], y = line[2 * i], z = cp.z } end
    a.drive = nil
    a.pos = at(cp.at - 2)
    step(100)
    check(not a.sent.gate.warn, "behind the gate again: no warning")
    local where = cp.at - 2
    a.drive = function(g)
        where = where - 0.03
        local p, q, f = at(math.floor(where)), at(math.floor(where) + 1), where % 1
        g.pos = { x = p.x + (q.x - p.x) * f, y = p.y + (q.y - p.y) * f, z = p.z }
    end
    step(2600)
    check(a.sent.gate.warn == "wrong", "driving back along the track: wrong way")
    a.drive = nil
end
server.commands.race.run({ source = 1 }, { action = "leave" })
step(300)
a.drive = nil
check(a.sent.left and a.sent.gate.on == false and not a.frozen, "/race leave ends it for them")
a.pos = { x = C.hub.x, y = C.hub.y, z = C.hub.z }
step(300)
check(labels(a) == "Race", "and the hub is open again")

-- Driving each track along its line, both warnings stay off ------------------------
for _, t in ipairs(TRACKS) do
    a.pos = { x = C.hub.x, y = C.hub.y, z = C.hub.z }
    step(100)
    server.on["races:host"]({ source = 1 }, t.id, 1)
    server.on["races:go"]({ source = 1 })
    step(C.countdown + 100)
    local n, where, warned = #t.line // 2, 1, nil
    a.drive = function(g)
        where = where + 0.05   -- 50 m/s
        local i, f = (math.floor(where) - 1) % n + 1, where % 1
        local j = i % n + 1
        g.pos = { x = t.line[2 * i - 1] * (1 - f) + t.line[2 * j - 1] * f, y = t.line[2 * i] * (1 - f) + t.line[2 * j] * f, z = t.checkpoints[1].z }
        local cps, best = t.checkpoints, nil
        for _, cp in ipairs(cps) do if (g.pos.x - cp.x) ^ 2 + (g.pos.y - cp.y) ^ 2 < 3600 then g.pos.z = cp.z end end
        if g.sent.gate.warn then warned = warned or g.sent.gate.warn .. " at " .. where end
    end
    a.sent.over = nil
    step(math.min(240000, t.length / 50 * 1000 * 1.4 + 8000))
    a.drive = nil
    assert(not warned, t.id .. ": " .. tostring(warned))
    assert(a.sent.over and a.sent.over.results[1].finished, t.id .. ": not finished, " .. (a.sent.standings.rows[1].passed) .. " passed")
    step(C.results + 100)
end
check(a.zones[#a.zones].zone == 4 and server.store.zones_c5r_id1[4], "zones on the longest track too")
check(true, "all ten tracks can be driven to the end with no false warning")
a.pos = { x = C.hub.x, y = C.hub.y, z = C.hub.z }
step(300)

-- Leaving --------------------------------------------------------------------------
server.on["races:host"]({ source = 1 }, "c5r", 1)
server.on["races:join"]({ source = 2 })
step(100)
server.on["player:dropped"]({}, 1)
clients[1] = nil
step(200)
check(labels(b) == "Leave,Start", "the host left: the next one can start it")
step(C.lobby + 1000)
check(b.moved and #b.sent.start.racers == 1, "and it starts by itself in the end")
server.on["player:dropped"]({}, 2)
clients[2] = nil
step(300)
check(labels(late) == "Race", "everyone gone: the hub is free")

-- The game's blips not found: every circuit from one spot, as before v0.5.0.
PLACES[0xDA361677] = nil
do
    local g, n = client(4, true), 0
    g.env.Log.warn = function() n = n + 1 end
    g.env.RACES_TEST.look()
    step(200)
    press(4)
    check(n == 1 and #g.sent.menu.tracks == 10, "blips not found: said once, and all ten can still be raced")
end
print("all passed")
