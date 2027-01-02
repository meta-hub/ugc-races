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
        teleport = function(p, to) clients[p].to = to; clients[p].pos = { x = to.x, y = to.y, z = to.z }; clients[p].heading = to.heading; clients[p].moved = true end,
    }
    load(e, { "config.lua", "tracks.lua", "server.lua" })
    server.env = e
end
local TRACKS, C = server.env.TRACKS, server.env.CONFIG
local HUB = { x = -6764.0, y = 2162.0, z = 17.6 }      -- by the Gellhorn starts
local byId = {}
for _, t in ipairs(TRACKS) do byId[t.id] = t end

-- The game's race blips, one of another sort of place, and one of the same sort far off.
local PLACES = {
    [0xC36784C5] = { x = HUB.x + 6.25, y = HUB.y - 3.5, z = HUB.z + 1.2 },
    [0xDA361677] = { x = HUB.x + 140.5, y = HUB.y + 160, z = HUB.z },
    [0xB0205E37] = { x = HUB.x - 71.3, y = HUB.y - 82.6, z = HUB.z - 2 },
    [0x11111111] = { x = HUB.x + 900, y = HUB.y, z = HUB.z },
}
-- The others are by their first track, up to a few hundred metres off and higher or lower; one is far off.
for i, v in ipairs(C.venues) do
    local g = byId[v.tracks[1]].grid[1]
    PLACES[v.place] = PLACES[v.place] or { x = g.x + i * 27.3, y = g.y - i * 19.1, z = g.z + i % 5 * 7 - 14 }
end
PLACES[0xABA2F237] = { x = -3700.5, y = 210.25, z = 30 }
local function client(id, bare)
    local g = { id = id, on = {}, sent = {}, zones = {}, said = {}, prompts = {}, n = 0, marks = 0, car = 500 + id, cars = {},
        pos = { x = HUB.x, y = HUB.y + id, z = HUB.z } }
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
        GetEntitySpeed = function() return 50 end, GetEntityHeading = function() return id / 10 end,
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
local function at(p) return { x = p.x, y = p.y, z = p.z } end
local function apart(p, q) return math.sqrt((p.x - q.x) ^ 2 + (p.y - q.y) ^ 2) end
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
check(#TRACKS == 40, "forty tracks")
for n, t in ipairs(TRACKS) do
    local native = n > 10
    assert(#t.grid == (native and #t.grid or 16) and #t.grid >= 6 and #t.checkpoints >= 4, t.id)
    -- The middle of the grid to a little way down the track.
    for i, a in ipairs(t.grid) do
        for j = i + 1, #t.grid do
            local b = t.grid[j]
            assert(apart(a, b) > (native and 3.2 or 6), t.id .. ": places " .. i .. " and " .. j .. " overlap")
        end
        -- Facing the front: each place is behind the last.
        if i > 2 and not native then
            local p = t.grid[i - 2]
            local ahead = (p.x - a.x) * -math.sin(a.h) + (p.y - a.y) * math.cos(a.h)
            assert(ahead > 5, t.id .. ": place " .. i .. " faces the wrong way")
        end
    end
    assert(#t.line >= 80 and (not t.oneway or t.laps == 1), t.id)
    if t.oneway then
        assert(t.checkpoints[#t.checkpoints].at == #t.line // 2, t.id .. ": the line ends at the finish")
        for i = 2, #t.checkpoints do assert(t.checkpoints[i].at > t.checkpoints[i - 1].at, t.id .. ": gates in order") end
        local near = math.huge
        for _, g in ipairs(t.grid) do near = math.min(near, apart({ x = t.line[1], y = t.line[2] }, g)) end
        assert(near < 6, t.id .. ": and starts at the back of the grid")
    end
    for _, cp in ipairs(t.checkpoints) do
        for _, e in ipairs { cp.a, cp.b } do
            assert((cp.x - e[1]) ^ 2 + (cp.y - e[2]) ^ 2 < cp.r ^ 2, t.id .. ": a gate narrower than the track")
        end
    end
end
for i = 1, 10, 2 do
    local a, b = TRACKS[i].states, TRACKS[i + 1].states
    assert(#a == 3 and #b == 3 and a[1][2] == b[1][2] and a[1][2] ~= TRACKS[i + 2].states[1][2])
end
do
    local where = {}
    for _, v in ipairs(C.venues) do
        for _, id in ipairs(v.tracks) do assert(byId[id] and not where[id], id); where[id] = true end
    end
    for _, t in ipairs(TRACKS) do assert(where[t.id], t.id .. " can't be raced from anywhere") end
    check(#C.venues == 15, "each is raced from one of the fifteen starts")
end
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
        b.pos = { x = at.x + far * 0.6, y = at.y - far * 0.8, z = HUB.z }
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
for i, v in ipairs(C.venues) do
    local p, was = PLACES[v.place], b.pos
    b.pos = { x = p.x + 19.8, y = p.y + 26.4, z = p.z }      -- 33 m off
    step(60)
    assert(labels(b) == "Race", ("%08X: %s"):format(v.place, labels(b)))
    press(2)
    assert(#b.sent.menu.tracks == #v.tracks and b.sent.menu.tracks[1].id, ("%08X's tracks"):format(v.place))
    b.on["ui:message"]({}, { type = "close" })
    b.pos = was
end
check(true, "and at the fourteen others, each found to within 2 m, with circuits of their own")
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
check(labels(b) == "Join" and b.said[1]:find("P1 is setting up a race: Gellhorn 1, 2 laps"), "others are told, and can join")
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
check(layoutOf(a) == c1.states[1][2] and select(2, layoutOf(b)) == c1.states[1][2] and select(3, layoutOf(b)) == 0x639C4FFC, "the circuit's barriers are put out")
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
check(labels(late) == "" and late.sent.hub.kind == "on" and late.sent.hub.track == "Gellhorn 1" and late.sent.hub.lap == 1, "nobody can set up a race during one")
step(20000)
check(a.sent.standings.rows[1].id == 1 and a.sent.standings.rows[2].id == 2, "the faster car leads")
local mine, theirs = a.sent.standings.rows, b.sent.standings.rows
check(mine[1].gap == nil and mine[2].gap > 0 and theirs[1].gap == -mine[2].gap, "each sees how far off the other is: " .. mine[2].gap .. " ms")
check(mine[2].x and a.sent.gate.after and not a.sent.gate.warn and a.sent.gate.turn and a.sent.gate.speed == 50, "both gates are drawn, with the way there and the speed, and no warning")
check(layoutOf(late) == c1.states[1][2], "one who joins the server during it has the barriers too")
for _ = 1, 240 do if not a.sent.over then step(500) end end
check(next(a.map) == nil and next(late.map) == nil, "they are taken away after it")
local function unmarked(g) return #g.blips == 2 and g.blips[1].hidden and g.blips[2].hidden end
check(unmarked(a) and unmarked(b), "the marks leave the map after it")
check(late.sent.hub.kind ~= "on", "the hint is over too")
do
    a.go, b.go = nil, nil
    local far = apart(a.pos, HUB)
    a.to = nil
    step(C.back - 1500)
    check(a.to == nil and far > 30, "they are left where they finished for a moment")
    step(2500)
    check(apart(a.pos, { x = HUB.x, y = HUB.y + 1 }) < 0.1 and apart(b.pos, { x = HUB.x, y = HUB.y + 2 }) < 0.1
        and a.to.heading == 0.1 and b.to.heading == 0.2, "then each is put back where they set off from, facing the same way")
end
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
for _, g in pairs(clients) do g.pos, g.go, g.drive = { x = HUB.x, y = HUB.y + g.id, z = HUB.z }, nil, nil end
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
step(C.back + 600)
check(apart(a.pos, { x = HUB.x, y = HUB.y + 1 }) < 0.1, "and puts them back too")
a.pos = { x = HUB.x, y = HUB.y, z = HUB.z }
step(300)
check(labels(a) == "Race", "and the hub is open again")

-- Driving each track along its line, both warnings stay off ------------------------
for _, t in ipairs(TRACKS) do
    a.pos = { x = HUB.x, y = HUB.y, z = HUB.z }
    step(100)
    server.on["races:host"]({ source = 1 }, t.id, 1)
    server.on["races:go"]({ source = 1 })
    step(2500)
    assert(apart(a.pos, t.grid[1]) < 0.1 and #t.states == 0 or next(a.map), t.id .. ": barriers")
    for _, s in ipairs(t.states) do
        assert((a.map[s[1] >= 0x80000000 and s[1] - 0x100000000 or s[1]] or 0) & 0xFFFFFFFF == s[2], t.id .. ": barriers")
    end
    step(C.countdown - 2400)
    local n, where, warned = #t.line // 2, t.oneway and 1 or t.checkpoints[#t.checkpoints].at, nil   -- from the start line
    local pace = 1 / (t.length / n)      -- points a metre
    a.drive = function(g)
        where = where + pace             -- 50 m/s
        if t.oneway then where = math.min(where, n - 0.001) end
        local i, f = (math.floor(where) - 1) % n + 1, where % 1
        local j = i % n + 1
        g.pos = { x = t.line[2 * i - 1] * (1 - f) + t.line[2 * j - 1] * f, y = t.line[2 * i] * (1 - f) + t.line[2 * j] * f, z = t.checkpoints[1].z }
        local ahead = math.huge          -- as high as the gate it is at or coming to
        for _, cp in ipairs(t.checkpoints) do
            local d = (cp.at - where + 1) % n
            if d < ahead then ahead, g.pos.z = d, cp.z end
        end
        if g.sent.gate.warn then warned = warned or g.sent.gate.warn .. " at " .. where end
    end
    a.sent.over = nil
    step(math.min(240000, t.length / 50 * 1000 * 1.4 + 8000))
    a.drive = nil
    assert(not warned, t.id .. ": " .. tostring(warned))
    assert(a.sent.over and a.sent.over.results[1].finished, t.id .. ": not finished, " .. (a.sent.standings.rows[1].passed) .. " passed")
    assert(next(a.map) == nil, t.id .. ": barriers left out")
    step(C.results + 100)
    assert(apart(a.to, HUB) < 0.1, t.id .. ": not put back")
end
check(a.zones[#a.zones].zone == 4 and server.store.zones_c5r_id1[4], "zones on the longest track too")
do
    server.on["races:host"]({ source = 1 }, "s1", 5)
    check(server.env.RACES_TEST.lobby().laps == 1, "a race from A to B has no laps")
    server.on["races:leave"]({ source = 1 })
end
check(true, "all forty tracks can be driven to the end with no false warning")
a.pos = { x = HUB.x, y = HUB.y, z = HUB.z }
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

-- One of the game's blips not found: its tracks are raced from their own grids, the rest as ever.
PLACES[0xDA361677], PLACES[0xF13DBBB8] = nil, nil
do
    local g, n = client(4, true), 0
    g.env.Log.warn = function() n = n + 1 end
    g.env.RACES_TEST.look()
    g.pos = at(PLACES[0xC36784C5])
    step(200)
    press(4)
    check(n == 2 and #g.sent.menu.tracks == 3, "blips not found: said once each, the other starts still work")
    g.on["ui:message"]({}, { type = "close" })
    for _, id in ipairs { "c1r", "c4r", "c6", "m3", "m4", "m5", "m6", "m7", "m8" } do
        g.pos = at(byId[id].grid[1])
        step(200)
        press(4)
        local there
        for _, t in ipairs(g.sent.menu.tracks) do there = there or t.id == id end
        assert(there, id .. " isn't offered at its grid")
        g.on["ui:message"]({}, { type = "close" })
    end
    check(true, "and each of its tracks can be raced from its grid")
end
print("all passed")
